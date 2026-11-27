-- ============================================================
-- 02 - DADOS: salas, recursos, usuarios e 10.000+ reservas (item 3.4)
-- ============================================================

INSERT INTO sala (nome, capacidade) VALUES
 ('Lab Banco de Dados', 40), ('Lab Redes', 30), ('Lab IA', 25), ('Lab Robotica', 20),
 ('Sala 301', 60), ('Sala 302', 50), ('Sala de Estudos A', 10), ('Auditorio', 120);

INSERT INTO recurso (nome) VALUES ('Projetor'), ('Computadores'), ('Lousa Digital'), ('Ar-condicionado');

INSERT INTO sala_recurso (sala_id, recurso_id, quantidade) VALUES
 (1,1,1),(1,2,40),(1,4,2),
 (2,1,1),(2,2,30),
 (3,2,25),(3,3,1),
 (4,2,20),(4,4,1),
 (5,1,1),(5,3,1),
 (6,1,1),
 (7,3,1),
 (8,1,2),(8,4,4);

-- 3 usuarios fixos para os testes + 497 gerados
INSERT INTO usuario (nome, email, tipo) VALUES
 ('Ana Silva',    'ana@escola.edu',    'ALUNO'),
 ('Carlos Souza', 'carlos@escola.edu', 'ALUNO'),
 ('Prof. Marcos', 'marcos@escola.edu', 'PROFESSOR');

INSERT INTO usuario (nome, email, tipo)
SELECT 'Usuario ' || g, 'user' || g || '@escola.edu',
       CASE WHEN g % 10 = 0 THEN 'PROFESSOR' ELSE 'ALUNO' END
FROM generate_series(4, 500) g;

-- 10.500 reservas historicas (CONCLUIDA/CANCELADA) com generate_series + random().
-- Cada uma ocupa um horario unico por sala, entao nao ha conflito.
INSERT INTO reserva (sala_id, usuario_id, periodo, num_participantes, status)
SELECT ((g - 1) % 8) + 1,
       floor(random() * 500 + 1)::int,
       tstzrange(d, d + INTERVAL '2 hours', '[)'),
       floor(random() * 10 + 1)::int,
       CASE WHEN random() < 0.85 THEN 'CONCLUIDA'::status_reserva ELSE 'CANCELADA'::status_reserva END
FROM (
    SELECT g,
           date_trunc('day', now()) - INTERVAL '400 days'
             + ((g - 1) / 8 / 5) * INTERVAL '1 day'            -- 5 faixas de horario por dia
             + (8 + 2 * (((g - 1) / 8) % 5)) * INTERVAL '1 hour' AS d
    FROM generate_series(1, 10500) g
) t;

-- Algumas reservas ATIVAS futuras para demonstrar na aplicacao (via function)
SELECT criar_reserva(1, 1, date_trunc('day', now()) + INTERVAL '1 day 14 hours',
                           date_trunc('day', now()) + INTERVAL '1 day 16 hours', 20);
SELECT criar_reserva(2, 3, date_trunc('day', now()) + INTERVAL '1 day 09 hours',
                           date_trunc('day', now()) + INTERVAL '1 day 11 hours', 15);

REFRESH MATERIALIZED VIEW mv_ocupacao_mensal;
ANALYZE;