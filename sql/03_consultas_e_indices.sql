-- ============================================================
-- 03 - 5 CONSULTAS ANALITICAS + 2 INDICES COM EXPLAIN ANALYZE (item 3.4)
-- Execute no psql ou pgAdmin como superusuario (postgres) no banco reservas_db
-- ============================================================

-- C1 (JOIN + GROUP BY): total de reservas e horas concluidas por sala
-- Pergunta de negocio: quais salas sao mais usadas?
SELECT s.nome,
       COUNT(*) AS reservas, -- Total de reservas concluidas na sala
       -- Calcula a duracao em segundos (EPOCH), converte para horas (/ 3600), soma e arredonda
       ROUND(SUM(EXTRACT(EPOCH FROM upper(r.periodo) - lower(r.periodo)) / 3600)::numeric, 0) AS horas
FROM reserva r JOIN sala s ON s.id = r.sala_id
WHERE r.status = 'CONCLUIDA' -- Considera apenas reservas efetivamente utilizadas
GROUP BY s.nome
ORDER BY horas DESC;         -- Ordena da sala mais utilizada para a menos utilizada

-- C2 (GROUP BY + HAVING): usuarios com mais de 25 cancelamentos
-- Pergunta de negocio: quem cancela demais?
SELECT u.nome, COUNT(*) AS cancelamentos
FROM reserva r JOIN usuario u ON u.id = r.usuario_id
WHERE r.status = 'CANCELADA' -- Filtra primeiro apenas registros cancelados
GROUP BY u.nome
HAVING COUNT(*) >= 5         -- HAVING filtra os grupos apos o COUNT (diferente do WHERE)
ORDER BY cancelamentos DESC;

-- C3 (SUBCONSULTA): salas com mais reservas que a media geral das salas
-- Pergunta de negocio: quais salas tem demanda acima da media?
SELECT s.nome, COUNT(*) AS reservas
FROM reserva r JOIN sala s ON s.id = r.sala_id
GROUP BY s.nome
-- A subconsulta interna conta as reservas por sala e a externa calcula a media (AVG) entre elas
HAVING COUNT(*) > (
    SELECT AVG(qtd)
    FROM (
        SELECT COUNT(*) AS qtd
        FROM reserva
        GROUP BY sala_id
    ) t
);

-- C4 (CTE - Common Table Expression): reservas por mes nos ultimos 6 meses
-- Pergunta de negocio: como evolui a demanda mes a mes?
WITH por_mes AS (
    -- Tabela temporaria nomeada que agrupa reservas nao canceladas por ano-mes ('YYYY-MM')
    SELECT to_char(lower(periodo), 'YYYY-MM') AS mes, COUNT(*) AS total
    FROM reserva
    WHERE status <> 'CANCELADA'
    GROUP BY 1
)
-- Consulta a CTE ordenando do mes mais recente para o mais antigo e pegando os 6 ultimos
SELECT * FROM por_mes ORDER BY mes DESC LIMIT 6;

-- C5 (WINDOW FUNCTION - RANK): ranking dos 3 usuarios que mais reservam em cada tipo (ALUNO e PROFESSOR)
-- Pergunta de negocio: quem sao os maiores usuarios de ALUNO e de PROFESSOR?
SELECT * FROM (
    SELECT u.tipo, u.nome, COUNT(*) AS reservas,
           -- RANK() OVER cria um ranking separado para cada u.tipo (PARTITION BY), ordenado por mais reservas
           RANK() OVER (PARTITION BY u.tipo ORDER BY COUNT(*) DESC) AS posicao
    FROM reserva r JOIN usuario u ON u.id = r.usuario_id
    GROUP BY u.tipo, u.nome
) x
WHERE posicao <= 3 -- Filtra apenas o Top 3 de cada categoria
ORDER BY tipo, posicao;

-- ============================================================
-- 2 INDICES: rode cada EXPLAIN ANALYZE ANTES e DEPOIS do CREATE INDEX e tire print
-- EXPLAIN ANALYZE executa a query e mostra o plano escolhido (Seq Scan vs Index Scan) e o tempo real.
-- (se os indices ja existirem, apague antes: DROP INDEX idx_reserva_usuario; DROP INDEX idx_reserva_status_inicio;)
-- ============================================================

-- Indice 1: reservas de um usuario (acelera v_reservas_usuario e a regra das 3 reservas futuras no fn_regras)
EXPLAIN ANALYZE SELECT * FROM reserva WHERE usuario_id = 42;      -- ANTES: Seq Scan (le a tabela toda)
CREATE INDEX idx_reserva_usuario ON reserva (usuario_id);         -- Cria indice B-Tree na coluna usuario_id
EXPLAIN ANALYZE SELECT * FROM reserva WHERE usuario_id = 42;      -- DEPOIS: Index/Bitmap Scan (vai direto nas linhas)

-- Indice 2: indice composto + funcional por status e data de inicio (lower(periodo))
-- Acelera buscas por reservas ATIVAS futuras (usado no fn_regras e em relatorios de agenda futura)
EXPLAIN ANALYZE SELECT * FROM reserva
WHERE status = 'ATIVA' AND lower(periodo) > now();                -- ANTES: Seq Scan (le todas as 10.500+ linhas)
CREATE INDEX idx_reserva_status_inicio ON reserva (status, (lower(periodo))); -- Indexa status + expressao lower(periodo)
EXPLAIN ANALYZE SELECT * FROM reserva
WHERE status = 'ATIVA' AND lower(periodo) > now();                -- DEPOIS: Index Scan (le apenas as poucas linhas ativas)
