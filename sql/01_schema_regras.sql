-- ============================================================
-- 01 - ESTRUTURA DO BANCO (itens 3.1, 3.2, 3.3, 3.4 e 3.5 do roteiro)
-- Rode em um banco vazio (ex.: reservas_db)
-- ============================================================

CREATE EXTENSION IF NOT EXISTS btree_gist;   -- permite "sala_id WITH =" dentro do GiST

-- ---------- 3.2 DOMAIN e ENUM ----------
CREATE DOMAIN email_valido AS VARCHAR(120) CHECK (VALUE LIKE '%_@_%.__%');
CREATE TYPE status_reserva AS ENUM ('ATIVA', 'CANCELADA', 'CONCLUIDA');

-- ---------- 3.1 / 3.2 TABELAS (6, em 3FN) ----------
CREATE TABLE usuario (
    id    SERIAL PRIMARY KEY,
    nome  VARCHAR(100) NOT NULL,
    email email_valido NOT NULL UNIQUE,
    tipo  VARCHAR(10)  NOT NULL CHECK (tipo IN ('ALUNO', 'PROFESSOR'))
);

CREATE TABLE sala (
    id         SERIAL PRIMARY KEY,
    nome       VARCHAR(60) NOT NULL UNIQUE,
    capacidade INT NOT NULL CHECK (capacidade > 0)
);

CREATE TABLE recurso (
    id   SERIAL PRIMARY KEY,
    nome VARCHAR(60) NOT NULL UNIQUE
);

-- CASCADE: se a sala/recurso deixa de existir, o vinculo perde o sentido
CREATE TABLE sala_recurso (
    sala_id    INT NOT NULL REFERENCES sala(id)    ON DELETE CASCADE,
    recurso_id INT NOT NULL REFERENCES recurso(id) ON DELETE CASCADE,
    quantidade INT NOT NULL CHECK (quantidade > 0),
    PRIMARY KEY (sala_id, recurso_id)
);

-- RESTRICT: nao se apaga sala/usuario que ja tem historico de reservas
CREATE TABLE reserva (
    id                SERIAL PRIMARY KEY,
    sala_id           INT NOT NULL REFERENCES sala(id)    ON DELETE RESTRICT,
    usuario_id        INT NOT NULL REFERENCES usuario(id) ON DELETE RESTRICT,
    periodo           TSTZRANGE NOT NULL CHECK (NOT isempty(periodo)),
    num_participantes INT NOT NULL CHECK (num_participantes > 0),
    status            status_reserva NOT NULL DEFAULT 'ATIVA',
    -- OBRIGATORIO: impede sobreposicao de horario na mesma sala (so entre reservas ATIVAS)
    CONSTRAINT sem_conflito EXCLUDE USING gist (sala_id WITH =, periodo WITH &&)
        WHERE (status = 'ATIVA')
);

-- Sem FK de proposito: o log deve sobreviver mesmo que a reserva seja apagada
CREATE TABLE log_reserva (
    id          SERIAL PRIMARY KEY,
    reserva_id  INT NOT NULL,
    operacao    VARCHAR(10) NOT NULL,          -- INSERCAO, ALTERACAO, CANCELAMENTO
    status_novo status_reserva NOT NULL,
    data_evento TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ---------- 3.3 TRIGGER (a): AUDITORIA ----------
CREATE FUNCTION fn_auditoria() RETURNS TRIGGER LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO log_reserva (reserva_id, operacao, status_novo)
    VALUES (NEW.id,
            CASE WHEN TG_OP = 'INSERT' THEN 'INSERCAO'
                 WHEN NEW.status = 'CANCELADA' THEN 'CANCELAMENTO'
                 ELSE 'ALTERACAO' END,
            NEW.status);
    RETURN NEW;
END $$;

CREATE TRIGGER trg_auditoria AFTER INSERT OR UPDATE ON reserva
FOR EACH ROW EXECUTE FUNCTION fn_auditoria();

-- ---------- 3.3 TRIGGER (b): REGRAS DE NEGOCIO ----------
-- capacidade, duracao maxima de 4h e maximo de 3 reservas ativas futuras por usuario
CREATE FUNCTION fn_regras() RETURNS TRIGGER LANGUAGE plpgsql AS $$
DECLARE
    v_cap INT;
    v_qtd INT;
BEGIN
    IF NEW.status <> 'ATIVA' THEN
        RETURN NEW;
    END IF;

    SELECT capacidade INTO v_cap FROM sala WHERE id = NEW.sala_id;
    IF NEW.num_participantes > v_cap THEN
        RAISE EXCEPTION 'Capacidade excedida: a sala comporta % pessoas e foram pedidas %.',
            v_cap, NEW.num_participantes;
    END IF;

    IF upper(NEW.periodo) - lower(NEW.periodo) > INTERVAL '4 hours' THEN
        RAISE EXCEPTION 'Duracao maxima excedida: uma reserva pode ter no maximo 4 horas.';
    END IF;

    SELECT COUNT(*) INTO v_qtd FROM reserva
    WHERE usuario_id = NEW.usuario_id AND status = 'ATIVA'
      AND lower(periodo) > now() AND id IS DISTINCT FROM NEW.id;
    IF v_qtd >= 3 AND lower(NEW.periodo) > now() THEN
        RAISE EXCEPTION 'Limite atingido: o usuario ja possui 3 reservas ativas futuras.';
    END IF;

    RETURN NEW;
END $$;

CREATE TRIGGER trg_regras BEFORE INSERT OR UPDATE ON reserva
FOR EACH ROW EXECUTE FUNCTION fn_regras();

-- ---------- 3.3 FUNCTIONS ----------
-- SECURITY DEFINER: roda com permissao do dono, assim a role app_reservas
-- consegue gravar na tabela SEM ter acesso direto a ela (item 3.5)

-- criar_reserva: valida e insere (a function inteira roda em uma unica transacao)
CREATE FUNCTION criar_reserva(p_sala INT, p_usuario INT, p_inicio TIMESTAMPTZ,
                              p_fim TIMESTAMPTZ, p_participantes INT)
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
    v_id INT;
BEGIN
    IF p_fim <= p_inicio THEN
        RAISE EXCEPTION 'Horario invalido: o fim deve ser depois do inicio.';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM sala WHERE id = p_sala) THEN
        RAISE EXCEPTION 'Sala % nao existe.', p_sala;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM usuario WHERE id = p_usuario) THEN
        RAISE EXCEPTION 'Usuario % nao existe.', p_usuario;
    END IF;

    INSERT INTO reserva (sala_id, usuario_id, periodo, num_participantes)
    VALUES (p_sala, p_usuario, tstzrange(p_inicio, p_fim, '[)'), p_participantes)
    RETURNING id INTO v_id;
    RETURN v_id;
EXCEPTION
    WHEN exclusion_violation THEN
        RAISE EXCEPTION 'Conflito de horario: a sala % ja esta reservada nesse periodo.', p_sala;
END $$;

-- cancelar_reserva (funcionalidade 3 da aplicacao)
CREATE FUNCTION cancelar_reserva(p_id INT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
    UPDATE reserva SET status = 'CANCELADA' WHERE id = p_id AND status = 'ATIVA';
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Reserva % nao encontrada ou nao esta ativa.', p_id;
    END IF;
END $$;

-- taxa_ocupacao(sala, mes): % de horas reservadas no mes (expediente de 14h/dia)
-- exemplo: SELECT taxa_ocupacao(1, '2026-11-01');
CREATE FUNCTION taxa_ocupacao(p_sala INT, p_mes DATE)
RETURNS NUMERIC LANGUAGE sql SECURITY DEFINER SET search_path = public AS $$
    SELECT ROUND(100.0 * COALESCE(SUM(EXTRACT(EPOCH FROM upper(periodo) - lower(periodo)) / 3600), 0)
                 / (14 * (date_trunc('month', p_mes)::date + INTERVAL '1 month'
                          - date_trunc('month', p_mes)::date) / INTERVAL '1 day'), 2)
    FROM reserva
    WHERE sala_id = p_sala AND status <> 'CANCELADA'
      AND lower(periodo) >= date_trunc('month', p_mes)
      AND lower(periodo) <  date_trunc('month', p_mes) + INTERVAL '1 month';
$$;

-- ---------- 3.4 VIEWS ----------
CREATE VIEW v_agenda_dia AS
SELECT r.id AS reserva_id, s.id AS sala_id, s.nome AS sala,
       lower(r.periodo)::date AS dia,
       to_char(lower(r.periodo), 'HH24:MI') AS inicio,
       to_char(upper(r.periodo), 'HH24:MI') AS fim,
       u.nome AS usuario, r.num_participantes, r.status
FROM reserva r
JOIN sala s    ON s.id = r.sala_id
JOIN usuario u ON u.id = r.usuario_id;

CREATE VIEW v_reservas_usuario AS
SELECT u.id AS usuario_id, u.nome AS usuario, r.id AS reserva_id, s.nome AS sala,
       lower(r.periodo) AS inicio, upper(r.periodo) AS fim, r.status
FROM usuario u
JOIN reserva r ON r.usuario_id = u.id
JOIN sala s    ON s.id = r.sala_id;

-- Materialized view: ocupacao mensal por sala (atualizar com REFRESH MATERIALIZED VIEW)
CREATE MATERIALIZED VIEW mv_ocupacao_mensal AS
SELECT s.id AS sala_id, s.nome AS sala,
       to_char(lower(r.periodo), 'YYYY-MM') AS mes,
       COUNT(*) AS total_reservas,
       ROUND(SUM(EXTRACT(EPOCH FROM upper(r.periodo) - lower(r.periodo)) / 3600)::numeric, 1) AS horas_ocupadas
FROM reserva r
JOIN sala s ON s.id = r.sala_id
WHERE r.status <> 'CANCELADA'
GROUP BY s.id, s.nome, to_char(lower(r.periodo), 'YYYY-MM');

-- ---------- 3.5 SEGURANCA: role app_reservas ----------
CREATE ROLE app_reservas LOGIN PASSWORD 'app123';
GRANT USAGE ON SCHEMA public TO app_reservas;
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM app_reservas;
GRANT SELECT  ON v_agenda_dia, v_reservas_usuario, mv_ocupacao_mensal TO app_reservas;
GRANT EXECUTE ON FUNCTION criar_reserva(INT, INT, TIMESTAMPTZ, TIMESTAMPTZ, INT) TO app_reservas;
GRANT EXECUTE ON FUNCTION cancelar_reserva(INT) TO app_reservas;
GRANT EXECUTE ON FUNCTION taxa_ocupacao(INT, DATE) TO app_reservas;