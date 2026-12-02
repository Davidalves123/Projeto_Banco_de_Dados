-- ============================================================
-- 02 - DADOS: salas, recursos, usuarios e 10.000+ reservas (item 3.4)
-- Popula o banco com massa de dados realista para testes de consultas e indices
-- ============================================================

-- Cadastra 8 salas/laboratorios com diferentes capacidades (IDs 1 a 8)
INSERT INTO sala (nome, capacidade) VALUES
 ('Lab Banco de Dados', 40), ('Lab Redes', 30), ('Lab IA', 25), ('Lab Robotica', 20),
 ('Sala 301', 60), ('Sala 302', 50), ('Sala de Estudos A', 10), ('Auditorio', 120);

-- Cadastra 4 tipos de recursos fisicos (IDs 1 a 4)
INSERT INTO recurso (nome) VALUES ('Projetor'), ('Computadores'), ('Lousa Digital'), ('Ar-condicionado');

-- Associa os recursos a cada sala com suas respectivas quantidades (tabela N:N sala_recurso)
INSERT INTO sala_recurso (sala_id, recurso_id, quantidade) VALUES
 (1,1,1),(1,2,40),(1,4,2),
 (2,1,1),(2,2,30),
 (3,2,25),(3,3,1),
 (4,2,20),(4,4,1),
 (5,1,1),(5,3,1),
 (6,1,1),
 (7,3,1),
 (8,1,2),(8,4,4);

-- Cadastra 3 usuarios fixos (IDs 1, 2 e 3) para facilitar demonstracoes na aplicacao
INSERT INTO usuario (nome, email, tipo) VALUES
 ('Ana Silva',    'ana@escola.edu',    'ALUNO'),
 ('Carlos Souza', 'carlos@escola.edu', 'ALUNO'),
 ('Prof. Marcos', 'marcos@escola.edu', 'PROFESSOR');

-- Gera mais 497 usuarios automaticamente (total de 500 usuarios) usando generate_series
-- A cada 10 usuarios (g % 10 = 0), 1 e PROFESSOR e os demais sao ALUNO
INSERT INTO usuario (nome, email, tipo)
SELECT 'Usuario ' || g, 'user' || g || '@escola.edu',
       CASE WHEN g % 10 = 0 THEN 'PROFESSOR' ELSE 'ALUNO' END
FROM generate_series(4, 500) g;

-- Gera 10.500 reservas historicas (CONCLUIDA ou CANCELADA) usando generate_series + random().
-- Distribuicao: 8 salas x 5 faixas de 2h por dia (08h-18h) = 40 reservas/dia (~262 dias),
-- garantindo horarios unicos por sala e evitando conflitos.
INSERT INTO reserva (sala_id, usuario_id, periodo, num_participantes, status)
SELECT ((g - 1) % 8) + 1,                                          -- Alterna entre as salas de ID 1 a 8
       floor(random() * 500 + 1)::int,                             -- Sorteia um usuario entre 1 e 500
       tstzrange(d, d + INTERVAL '2 hours', '[)'),                 -- Cada reserva tem duracao fixa de 2 horas
       floor(random() * 10 + 1)::int,                              -- Sorteia de 1 a 10 participantes (cabe em todas as salas)
       -- ~85% das reservas ficam como CONCLUIDA e ~15% como CANCELADA
       CASE WHEN random() < 0.85 THEN 'CONCLUIDA'::status_reserva ELSE 'CANCELADA'::status_reserva END
FROM (
    SELECT g,
           -- Comeca 400 dias atras e avanca 1 dia a cada 40 reservas (8 salas * 5 faixas)
           date_trunc('day', now()) - INTERVAL '400 days'
             + ((g - 1) / 8 / 5) * INTERVAL '1 day'                -- Avanca o dia
             + (8 + 2 * (((g - 1) / 8) % 5)) * INTERVAL '1 hour' AS d -- Faixas: 08h, 10h, 12h, 14h e 16h
    FROM generate_series(1, 10500) g
) t;

-- Cria 2 reservas ATIVAS para o dia seguinte usando a function criar_reserva (testa triggers e regras)
SELECT criar_reserva(1, 1, date_trunc('day', now()) + INTERVAL '1 day 14 hours',
                           date_trunc('day', now()) + INTERVAL '1 day 16 hours', 20);
SELECT criar_reserva(2, 3, date_trunc('day', now()) + INTERVAL '1 day 09 hours',
                           date_trunc('day', now()) + INTERVAL '1 day 11 hours', 15);

-- Popula a materialized view com os dados recem-inseridos para o relatorio mensal
REFRESH MATERIALIZED VIEW mv_ocupacao_mensal;

-- Atualiza as estatisticas internas do planejador de consultas do PostgreSQL (importante para o EXPLAIN ANALYZE)
ANALYZE;
