-- ============================================================
-- 01 - ESTRUTURA DO BANCO (itens 3.1, 3.2, 3.3, 3.4 e 3.5 do roteiro)
-- Rode em um banco vazio (ex.: reservas_db)
-- ============================================================

-- Habilita a extensao btree_gist: necessaria para combinar igualdade (=) em INT (sala_id)
-- com sobreposicao (&&) em intervalo de tempo (periodo) dentro de uma constraint EXCLUDE USING gist
CREATE EXTENSION IF NOT EXISTS btree_gist;

-- ---------- 3.2 DOMAIN e ENUM ----------
-- DOMAIN: cria um tipo reutilizavel baseado em VARCHAR(120) com validacao basica de formato de e-mail
CREATE DOMAIN email_valido AS VARCHAR(120) CHECK (VALUE LIKE '%_@_%.__%');

-- ENUM: restringe os valores possiveis do status de uma reserva apenas a esses 3 estados
CREATE TYPE status_reserva AS ENUM ('ATIVA', 'CANCELADA', 'CONCLUIDA');

-- ---------- 3.1 / 3.2 TABELAS (6, em 3FN) ----------

-- Tabela de usuarios que podem fazer reservas (alunos e professores)
CREATE TABLE usuario (
    id    SERIAL PRIMARY KEY,                                          -- Chave primaria auto-incrementada
    nome  VARCHAR(100) NOT NULL,                                       -- Nome obrigatorio
    email email_valido NOT NULL UNIQUE,                                -- Usa o DOMAIN email_valido; nao permite duplicados
    tipo  VARCHAR(10)  NOT NULL CHECK (tipo IN ('ALUNO', 'PROFESSOR')) -- Apenas ALUNO ou PROFESSOR
);

-- Tabela de salas e laboratorios disponiveis para reserva
CREATE TABLE sala (
    id         SERIAL PRIMARY KEY,                  -- Chave primaria auto-incrementada
    nome       VARCHAR(60) NOT NULL UNIQUE,         -- Nome unico da sala (ex.: 'Lab Redes')
    capacidade INT NOT NULL CHECK (capacidade > 0)  -- Capacidade maxima de pessoas (sempre positiva)
);

-- Tabela de tipos de recursos fisicos (ex.: Projetor, Computadores, Lousa Digital)
CREATE TABLE recurso (
    id   SERIAL PRIMARY KEY,
    nome VARCHAR(60) NOT NULL UNIQUE
);

-- Tabela associativa (N:N) entre sala e recurso: indica quantas unidades de cada recurso existem em cada sala
-- ON DELETE CASCADE: se uma sala ou recurso for apagado, o vinculo entre eles perde o sentido e e removido junto
CREATE TABLE sala_recurso (
    sala_id    INT NOT NULL REFERENCES sala(id)    ON DELETE CASCADE,
    recurso_id INT NOT NULL REFERENCES recurso(id) ON DELETE CASCADE,
    quantidade INT NOT NULL CHECK (quantidade > 0), -- Quantidade do recurso naquela sala
    PRIMARY KEY (sala_id, recurso_id)               -- Chave composta: evita cadastrar o mesmo recurso duas vezes na mesma sala
);

-- Tabela principal de reservas
-- ON DELETE RESTRICT: impede apagar sala ou usuario que ja possui historico de reservas
CREATE TABLE reserva (
    id                SERIAL PRIMARY KEY,
    sala_id           INT NOT NULL REFERENCES sala(id)    ON DELETE RESTRICT,
    usuario_id        INT NOT NULL REFERENCES usuario(id) ON DELETE RESTRICT,
    -- TSTZRANGE armazena inicio e fim com fuso horario em um unico intervalo; CHECK impede intervalo vazio
    periodo           TSTZRANGE NOT NULL CHECK (NOT isempty(periodo)),
    num_participantes INT NOT NULL CHECK (num_participantes > 0),
    status            status_reserva NOT NULL DEFAULT 'ATIVA', -- Toda nova reserva comeca como ATIVA
    -- OBRIGATORIO: constraint EXCLUDE usando indice GiST.
    -- Impede que duas reservas ATIVAS na mesma sala (sala_id WITH =) tenham horarios sobrepostos (periodo WITH &&).
    -- Tambem garante seguranca sob concorrencia (duas transacoes simultaneas nao conseguem reservar o mesmo horario).
    CONSTRAINT sem_conflito EXCLUDE USING gist (sala_id WITH =, periodo WITH &&)
        WHERE (status = 'ATIVA')
);

-- Tabela de auditoria: registra toda insercao, alteracao ou cancelamento ocorrido em reserva.
-- Sem FK (chave estrangeira) de proposito: o log deve permanecer intacto mesmo que uma reserva seja apagada.
CREATE TABLE log_reserva (
    id          SERIAL PRIMARY KEY,
    reserva_id  INT NOT NULL,                       -- ID da reserva afetada
    operacao    VARCHAR(15) NOT NULL,               -- Tipo do evento: INSERCAO, ALTERACAO ou CANCELAMENTO
    status_novo status_reserva NOT NULL,            -- Status da reserva apos a operacao
    data_evento TIMESTAMPTZ NOT NULL DEFAULT now()  -- Data e hora exatas em que o evento ocorreu
);

-- ---------- 3.3 TRIGGER (a): AUDITORIA ----------
-- Funcao de trigger: executada automaticamente apos cada INSERT ou UPDATE na tabela reserva.
-- NEW representa a nova linha que acabou de ser gravada; TG_OP informa o comando SQL ('INSERT' ou 'UPDATE').
CREATE FUNCTION fn_auditoria() RETURNS TRIGGER LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO log_reserva (reserva_id, operacao, status_novo)
    VALUES (NEW.id,
            -- Classifica a operacao: INSERT vira INSERCAO; UPDATE para CANCELADA vira CANCELAMENTO; demais viram ALTERACAO
            CASE WHEN TG_OP = 'INSERT' THEN 'INSERCAO'
                 WHEN NEW.status = 'CANCELADA' THEN 'CANCELAMENTO'
                 ELSE 'ALTERACAO' END,
            NEW.status);
    RETURN NEW; -- Retorno obrigatorio em funcoes de trigger por linha
END $$;

-- Trigger AFTER: roda DEPOIS que a insercao/alteracao passou por todas as validacoes,
-- garantindo que apenas operacoes efetivadas sejam registradas no log.
CREATE TRIGGER trg_auditoria AFTER INSERT OR UPDATE ON reserva
FOR EACH ROW EXECUTE FUNCTION fn_auditoria();

-- ---------- 3.3 TRIGGER (b): REGRAS DE NEGOCIO ----------
-- Valida automaticamente 3 regras antes de gravar uma reserva ATIVA:
--   1) Numero de participantes <= capacidade da sala
--   2) Duracao maxima de 4 horas
--   3) Maximo de 3 reservas ativas futuras por usuario
CREATE FUNCTION fn_regras() RETURNS TRIGGER LANGUAGE plpgsql AS $$
DECLARE
    v_cap INT; -- Guarda a capacidade maxima da sala consultada
    v_qtd INT; -- Guarda quantas reservas ativas futuras o usuario ja possui
BEGIN
    -- Se a reserva esta sendo cancelada ou concluida, nao precisa validar regras de reserva ativa
    IF NEW.status <> 'ATIVA' THEN
        RETURN NEW;
    END IF;

    -- Regra 1: busca a capacidade da sala e bloqueia se o numero de participantes exceder
    SELECT capacidade INTO v_cap FROM sala WHERE id = NEW.sala_id;
    IF NEW.num_participantes > v_cap THEN
        RAISE EXCEPTION 'Capacidade excedida: a sala comporta % pessoas e foram pedidas %.',
            v_cap, NEW.num_participantes;
    END IF;

    -- Regra 2: upper(periodo) - lower(periodo) calcula a duracao (fim - inicio); bloqueia se passar de 4h
    IF upper(NEW.periodo) - lower(NEW.periodo) > INTERVAL '4 hours' THEN
        RAISE EXCEPTION 'Duracao maxima excedida: uma reserva pode ter no maximo 4 horas.';
    END IF;

    -- Regra 3: conta quantas reservas ATIVAS futuras esse usuario ja tem
    -- "id IS DISTINCT FROM NEW.id" evita contar a propria reserva caso seja um UPDATE
    SELECT COUNT(*) INTO v_qtd FROM reserva
    WHERE usuario_id = NEW.usuario_id AND status = 'ATIVA'
      AND lower(periodo) > now() AND id IS DISTINCT FROM NEW.id;
    IF v_qtd >= 3 AND lower(NEW.periodo) > now() THEN
        RAISE EXCEPTION 'Limite atingido: o usuario ja possui 3 reservas ativas futuras.';
    END IF;

    RETURN NEW; -- Todas as regras passaram: libera a gravacao da linha NEW
END $$;

-- Trigger BEFORE: roda ANTES de gravar na tabela reserva.
-- Se fn_regras() disparar RAISE EXCEPTION, a gravacao e cancelada e nem o trg_auditoria e acionado.
CREATE TRIGGER trg_regras BEFORE INSERT OR UPDATE ON reserva
FOR EACH ROW EXECUTE FUNCTION fn_regras();

-- ---------- 3.3 FUNCTIONS ----------
-- SECURITY DEFINER: a funcao roda com as permissoes de quem a criou (dono do banco),
-- permitindo que a role restrita app_reservas crie/cancele reservas SEM ter acesso direto as tabelas (item 3.5).
-- SET search_path = public: boa pratica de seguranca em funcoes SECURITY DEFINER.

-- criar_reserva: valida parametros basicos, monta o intervalo tstzrange '[)' (fechado no inicio, aberto no fim)
-- e insere na tabela reserva, retornando o ID gerado. Toda a funcao roda em uma unica transacao.
CREATE FUNCTION criar_reserva(p_sala INT, p_usuario INT, p_inicio TIMESTAMPTZ,
                              p_fim TIMESTAMPTZ, p_participantes INT)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
    v_id INT; -- Recebe o ID gerado pelo INSERT ... RETURNING
BEGIN
    -- Validacoes iniciais com mensagens claras para o usuario
    IF p_fim <= p_inicio THEN
        RAISE EXCEPTION 'Horario invalido: o fim deve ser depois do inicio.';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM sala WHERE id = p_sala) THEN
        RAISE EXCEPTION 'Sala % nao existe.', p_sala;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM usuario WHERE id = p_usuario) THEN
        RAISE EXCEPTION 'Usuario % nao existe.', p_usuario;
    END IF;

    -- Insere a reserva; o intervalo '[)' permite reservas encostadas (ex.: 14:00-16:00 e 16:00-18:00 sem conflito)
    INSERT INTO reserva (sala_id, usuario_id, periodo, num_participantes)
    VALUES (p_sala, p_usuario, tstzrange(p_inicio, p_fim, '[)'), p_participantes)
    RETURNING id INTO v_id;
    RETURN v_id;
EXCEPTION
    -- Captura o erro da constraint EXCLUDE (sem_conflito) e devolve uma mensagem amigavel
    WHEN exclusion_violation THEN
        RAISE EXCEPTION 'Conflito de horario: a sala % ja esta reservada nesse periodo.', p_sala;
END $$;

-- cancelar_reserva (funcionalidade 3 da aplicacao): altera o status de ATIVA para CANCELADA
-- Ao atualizar o status, o trigger trg_auditoria registra automaticamente 'CANCELAMENTO' em log_reserva
CREATE FUNCTION cancelar_reserva(p_id INT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
    UPDATE reserva SET status = 'CANCELADA' WHERE id = p_id AND status = 'ATIVA';
    -- FOUND e uma variavel booleana do PL/pgSQL que indica se o comando anterior afetou alguma linha
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Reserva % nao encontrada ou nao esta ativa.', p_id;
    END IF;
END $$;

-- taxa_ocupacao(sala, mes): calcula o percentual (%) de horas reservadas no mes,
-- considerando um expediente de 14 horas por dia multiplicado pela quantidade de dias do mes.
-- Exemplo de uso: SELECT taxa_ocupacao(1, '2026-06-01');
CREATE FUNCTION taxa_ocupacao(p_sala INT, p_mes DATE)
RETURNS NUMERIC LANGUAGE sql SECURITY DEFINER SET search_path = public AS $$
    SELECT ROUND(
                 -- Total de horas reservadas no mes (COALESCE garante 0 se nao houver reservas)
                 100.0 * COALESCE(SUM(EXTRACT(EPOCH FROM upper(periodo) - lower(periodo)) / 3600), 0)
                 -- Dividido pelas horas disponiveis no mes: 14h/dia * numero de dias do mes
                 / (14 * ((date_trunc('month', p_mes) + INTERVAL '1 month')::date
                          - date_trunc('month', p_mes)::date)), 2)
    FROM reserva
    WHERE sala_id = p_sala AND status <> 'CANCELADA'
      -- Filtra apenas reservas cujo inicio cai dentro do mes informado
      AND lower(periodo) >= date_trunc('month', p_mes)
      AND lower(periodo) <  date_trunc('month', p_mes) + INTERVAL '1 month';
$$;

-- ---------- 3.4 VIEWS ----------

-- View 1 (tempo real): agenda diaria formatada com nome da sala, horario HH:MI e nome do usuario.
-- Usada pela opcao 1 do app.py (Agenda da sala).
CREATE VIEW v_agenda_dia AS
SELECT r.id AS reserva_id, s.id AS sala_id, s.nome AS sala,
       lower(r.periodo)::date AS dia,             -- Extrai apenas a data de inicio
       to_char(lower(r.periodo), 'HH24:MI') AS inicio, -- Formata hora de inicio (ex.: '14:00')
       to_char(upper(r.periodo), 'HH24:MI') AS fim,    -- Formata hora de fim (ex.: '16:00')
       u.nome AS usuario, r.num_participantes, r.status
FROM reserva r
JOIN sala s    ON s.id = r.sala_id
JOIN usuario u ON u.id = r.usuario_id;

-- View 2 (tempo real): historico completo de reservas por usuario, com nome da sala e periodo.
CREATE VIEW v_reservas_usuario AS
SELECT u.id AS usuario_id, u.nome AS usuario, r.id AS reserva_id, s.nome AS sala,
       lower(r.periodo) AS inicio, upper(r.periodo) AS fim, r.status
FROM usuario u
JOIN reserva r ON r.usuario_id = u.id
JOIN sala s    ON s.id = r.sala_id;

-- Materialized View: armazena em disco o relatorio consolidado de ocupacao mensal por sala.
-- Muito mais rapida para consultas analiticas; precisa de REFRESH MATERIALIZED VIEW para refletir novos dados.
-- Usada pela opcao 4 do app.py (Relatorio mensal).
CREATE MATERIALIZED VIEW mv_ocupacao_mensal AS
SELECT s.id AS sala_id, s.nome AS sala,
       to_char(lower(r.periodo), 'YYYY-MM') AS mes, -- Agrupa no formato 'AAAA-MM'
       COUNT(*) AS total_reservas,                  -- Quantidade de reservas nao canceladas no mes
       ROUND(SUM(EXTRACT(EPOCH FROM upper(r.periodo) - lower(r.periodo)) / 3600)::numeric, 1) AS horas_ocupadas
FROM reserva r
JOIN sala s ON s.id = r.sala_id
WHERE r.status <> 'CANCELADA'
GROUP BY s.id, s.nome, to_char(lower(r.periodo), 'YYYY-MM');

-- ---------- 3.5 SEGURANCA: role app_reservas ----------
-- Principio do menor privilegio: a aplicacao Python conecta com esta role restrita.
CREATE ROLE app_reservas LOGIN PASSWORD 'app123';
GRANT USAGE ON SCHEMA public TO app_reservas;
-- Remove qualquer permissao direta nas tabelas base (impede SELECT/INSERT/UPDATE/DELETE diretos)
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM app_reservas;
-- Libera apenas leitura nas views/materialized view
GRANT SELECT  ON v_agenda_dia, v_reservas_usuario, mv_ocupacao_mensal TO app_reservas;
-- Libera apenas execucao das functions de negocio (que rodam como SECURITY DEFINER)
GRANT EXECUTE ON FUNCTION criar_reserva(INT, INT, TIMESTAMPTZ, TIMESTAMPTZ, INT) TO app_reservas;
GRANT EXECUTE ON FUNCTION cancelar_reserva(INT) TO app_reservas;
GRANT EXECUTE ON FUNCTION taxa_ocupacao(INT, DATE) TO app_reservas;
