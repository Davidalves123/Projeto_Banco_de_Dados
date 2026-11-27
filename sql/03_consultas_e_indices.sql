-- ============================================================
-- 03 - 5 CONSULTAS ANALITICAS + 2 INDICES COM EXPLAIN ANALYZE (item 3.4)
-- ============================================================

-- C1 (JOIN + GROUP BY): total de reservas e horas por sala
-- Pergunta: quais salas sao mais usadas?
SELECT s.nome, COUNT(*) AS reservas,
       ROUND(SUM(EXTRACT(EPOCH FROM upper(r.periodo) - lower(r.periodo)) / 3600)::numeric, 0) AS horas
FROM reserva r JOIN sala s ON s.id = r.sala_id
WHERE r.status = 'CONCLUIDA'
GROUP BY s.nome
ORDER BY horas DESC;

-- C2 (GROUP BY + HAVING): usuarios com mais de 25 cancelamentos
-- Pergunta: quem cancela demais?
SELECT u.nome, COUNT(*) AS cancelamentos
FROM reserva r JOIN usuario u ON u.id = r.usuario_id
WHERE r.status = 'CANCELADA'
GROUP BY u.nome
HAVING COUNT(*) > 25
ORDER BY cancelamentos DESC;

-- C3 (SUBCONSULTA): salas com mais reservas que a media das salas
-- Pergunta: quais salas tem demanda acima da media?
SELECT s.nome, COUNT(*) AS reservas
FROM reserva r JOIN sala s ON s.id = r.sala_id
GROUP BY s.nome
HAVING COUNT(*) > (SELECT COUNT(*)::numeric / (SELECT COUNT(*) FROM sala) FROM reserva);

-- C4 (CTE): reservas por mes, ultimos 6 meses
-- Pergunta: como evolui a demanda mes a mes?
WITH por_mes AS (
    SELECT to_char(lower(periodo), 'YYYY-MM') AS mes, COUNT(*) AS total
    FROM reserva
    WHERE status <> 'CANCELADA'
    GROUP BY 1
)
SELECT * FROM por_mes ORDER BY mes DESC LIMIT 6;

-- C5 (WINDOW FUNCTION - RANK): ranking dos 3 usuarios que mais reservam em cada tipo
-- Pergunta: quem sao os maiores usuarios de ALUNO e de PROFESSOR?
SELECT * FROM (
    SELECT u.tipo, u.nome, COUNT(*) AS reservas,
           RANK() OVER (PARTITION BY u.tipo ORDER BY COUNT(*) DESC) AS posicao
    FROM reserva r JOIN usuario u ON u.id = r.usuario_id
    GROUP BY u.tipo, u.nome
) x
WHERE posicao <= 3
ORDER BY tipo, posicao;

-- ============================================================
-- 2 INDICES: rode cada EXPLAIN ANALYZE ANTES e DEPOIS do CREATE INDEX e tire print
-- (se os indices ja existirem, apague antes: DROP INDEX idx_reserva_usuario; DROP INDEX idx_reserva_status_inicio;)
-- ============================================================

-- Indice 1: reservas de um usuario (usado por v_reservas_usuario e pela regra das 3 reservas)
EXPLAIN ANALYZE SELECT * FROM reserva WHERE usuario_id = 42;      -- ANTES: Seq Scan
CREATE INDEX idx_reserva_usuario ON reserva (usuario_id);
EXPLAIN ANALYZE SELECT * FROM reserva WHERE usuario_id = 42;      -- DEPOIS: Index/Bitmap Scan

-- Indice 2: consulta por status e data de inicio
EXPLAIN ANALYZE SELECT * FROM reserva
WHERE status = 'ATIVA' AND lower(periodo) > now();                -- ANTES: Seq Scan
CREATE INDEX idx_reserva_status_inicio ON reserva (status, (lower(periodo)));
EXPLAIN ANALYZE SELECT * FROM reserva
WHERE status = 'ATIVA' AND lower(periodo) > now();                -- DEPOIS: Index Scan