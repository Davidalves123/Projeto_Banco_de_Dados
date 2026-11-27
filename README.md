# Sistema de Reserva de Salas e Laboratórios (PostgreSQL + Python)

## Como rodar
```powershell
docker compose up -d          # sobe o Postgres e executa sql/01 e sql/02 sozinho
pip install "psycopg[binary]"
python app.py
```
Sem Docker: crie o banco `reservas_db` e execute `sql/01_schema_regras.sql` e `sql/02_seed_10k.sql`. Depois ajuste a conexão no `app.py` se precisar.
Consultas e índices: `sql/03_consultas_e_indices.sql`. Rode no pgAdmin como superusuário, bloco a bloco, e tire print.

## Checklist do roteiro
| Item do PDF | Onde está |
|---|---|
| 4 funcionalidades | `app.py` (opções 1 a 4) |
| App sem regra de negócio | `app.py` só chama views/functions e imprime o erro do banco |
| ≥ 5 tabelas | usuario, sala, recurso, sala_recurso, reserva, log_reserva |
| DER + 3FN | seção abaixo |
| PK, FK com ON DELETE, UNIQUE, NOT NULL, CHECK | `01_schema_regras.sql` |
| DOMAIN e ENUM | `email_valido`, `status_reserva` |
| EXCLUDE USING gist + tstzrange | constraint `sem_conflito` |
| Trigger de auditoria | `trg_auditoria` |
| Trigger de regra de negócio | `trg_regras` (capacidade, 4h, máx. 3 reservas futuras) |
| criar_reserva, taxa_ocupacao | `01_schema_regras.sql` (+ cancelar_reserva) |
| RAISE EXCEPTION claros | triggers e functions |
| 2 views + 1 materialized view | `v_agenda_dia`, `v_reservas_usuario`, `mv_ocupacao_mensal` |
| 5 consultas (JOIN, GROUP BY/HAVING, subconsulta, CTE, window) | `03_consultas_e_indices.sql` |
| ≥ 10 mil reservas com generate_series/random() | `02_seed_10k.sql` (10.500) |
| 2 índices + EXPLAIN ANALYZE | `03_consultas_e_indices.sql` (**você precisa tirar os prints**) |
| Concorrência com 2 sessões | roteiro abaixo (**você precisa executar e anotar o resultado**) |
| Role app_reservas | fim do `01_schema_regras.sql` |

## DER conceitual
```mermaid
erDiagram
    USUARIO ||--o{ RESERVA : faz
    SALA ||--o{ RESERVA : recebe
    SALA }o--o{ RECURSO : "possui (quantidade)"
    RESERVA ||--o{ LOG_RESERVA : gera
```

## DER lógico
```mermaid
erDiagram
    usuario {
        int id PK
        varchar nome
        email_valido email UK
        varchar tipo
    }
    sala {
        int id PK
        varchar nome UK
        int capacidade
    }
    recurso {
        int id PK
        varchar nome UK
    }
    sala_recurso {
        int sala_id PK,FK
        int recurso_id PK,FK
        int quantidade
    }
    reserva {
        int id PK
        int sala_id FK
        int usuario_id FK
        tstzrange periodo
        int num_participantes
        status_reserva status
    }
    log_reserva {
        int id PK
        int reserva_id
        varchar operacao
        status_reserva status_novo
        timestamptz data_evento
    }
    usuario ||--o{ reserva : faz
    sala ||--o{ reserva : recebe
    sala ||--o{ sala_recurso : tem
    recurso ||--o{ sala_recurso : "esta em"
    reserva ||--o{ log_reserva : audita
```

## Justificativa da 3FN
- **1FN:** todos os atributos são atômicos. O N:N sala↔recurso virou a tabela `sala_recurso`, sem listas numa coluna.
- **2FN:** só `sala_recurso` tem chave composta, e `quantidade` depende da sala **e** do recurso juntos. As demais têm chave simples.
- **3FN:** nenhum atributo não-chave depende de outro não-chave. `reserva` guarda só `sala_id` e `usuario_id`, e nome, e-mail e capacidade ficam nas tabelas de origem.

## ON DELETE (justificativas)
- `sala_recurso` → **CASCADE**: sem a sala ou o recurso, o vínculo não faz sentido.
- `reserva` → **RESTRICT**: protege o histórico, e não se apaga sala ou usuário com reservas.
- `log_reserva` sem FK: o log de auditoria deve sobreviver à reserva.

## Concorrência (item 3.5)
Abra dois terminais `psql` (ou duas abas do pgAdmin) no `reservas_db`. Use datas futuras em ambos, por exemplo daqui a 10 dias.

| Passo | Sessão A | Sessão B |
|---|---|---|
| 1 | `BEGIN;` `SELECT criar_reserva(5,1,'2026-12-10 14:00','2026-12-10 16:00',10);` (não dê COMMIT) | |
| 2 | | `BEGIN;` `SELECT criar_reserva(5,2,'2026-12-10 15:00','2026-12-10 17:00',10);` → **fica travada, esperando** |
| 3 | `COMMIT;` | |
| 4 | | recebe: `Conflito de horario: a sala 5 ja esta reservada nesse periodo.` Depois `ROLLBACK;` |

**Resultado a anotar:** a B só destravou depois do COMMIT da A e foi rejeitada. A constraint `EXCLUDE` garante isso no banco, sem a aplicação fazer nada.
Se a A der `ROLLBACK` no passo 3, a B é aceita.

