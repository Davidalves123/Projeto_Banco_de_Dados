"""Casca em Python (psycopg, sem ORM). NENHUMA regra de negocio aqui: o banco valida tudo."""
import psycopg
from datetime import date

# Conecta ao PostgreSQL usando a role restrita 'app_reservas' (item 3.5).
# Essa role NAO tem acesso direto as tabelas: so pode consultar views e chamar functions.
conn = psycopg.connect("host=localhost port=5433 dbname=reservas_db user=app_reservas password=app123")


def executar(sql, params=()):
    """Executa uma instrucao SQL com parametros seguros (%s) contra SQL Injection.
    Se o banco recusar a operacao (via RAISE EXCEPTION ou constraint), desfaz a transacao
    e imprime apenas a mensagem de erro retornada pelo PostgreSQL."""
    try:
        with conn.cursor() as cur:
            cur.execute(sql, params)
            # Se a consulta retornou colunas (ex.: SELECT), busca todas as linhas
            linhas = cur.fetchall() if cur.description else []
        conn.commit()  # Confirma a transacao no banco
        return linhas
    except psycopg.Error as e:
        conn.rollback()  # Limpa o estado de erro da transacao para permitir novos comandos
        print("ERRO DO BANCO:", e.diag.message_primary)
        return None


def agenda():
    """Funcionalidade 1: consulta a agenda de uma sala em um dia especifico usando a view v_agenda_dia."""
    sala = input("ID da sala: ")
    # Se o usuario apertar Enter sem digitar data, usa a data de hoje
    dia = input("Dia (AAAA-MM-DD, Enter = hoje): ") or str(date.today())
    linhas = executar("SELECT reserva_id, inicio, fim, usuario, num_participantes, status "
                      "FROM v_agenda_dia WHERE sala_id = %s AND dia = %s ORDER BY inicio",
                      (sala, dia))
    for l in linhas or []:
        print(l)
    if linhas == []:
        print("Nenhuma reserva.")


def criar():
    """Funcionalidade 2: cria uma nova reserva chamando a function criar_reserva() no PostgreSQL.
    Todas as validacoes (conflito de horario, capacidade, duracao <= 4h, max. 3 futuras) ocorrem no banco."""
    sala = input("ID da sala: ")
    usuario = input("ID do usuario: ")
    inicio = input("Inicio (AAAA-MM-DD HH:MM): ")
    fim = input("Fim    (AAAA-MM-DD HH:MM): ")
    pessoas = input("Participantes: ")
    # Converte as strings de data/hora para timestamptz no proprio banco
    r = executar("SELECT criar_reserva(%s, %s, %s::timestamptz, %s::timestamptz, %s)",
                 (sala, usuario, inicio, fim, pessoas))
    if r is not None:
        print("Reserva criada, ID:", r[0][0])


def cancelar():
    """Funcionalidade 3: cancela uma reserva ativa chamando a function cancelar_reserva() no PostgreSQL.
    O cancelamento tambem dispara automaticamente o trigger de auditoria (log_reserva)."""
    r = executar("SELECT cancelar_reserva(%s)", (input("ID da reserva: "),))
    if r is not None:
        print("Reserva cancelada.")


def relatorio():
    """Funcionalidade 4: exibe o relatorio mensal de ocupacao consultando a materialized view mv_ocupacao_mensal."""
    mes = input("Mes (AAAA-MM): ")
    linhas = executar("SELECT sala, total_reservas, horas_ocupadas FROM mv_ocupacao_mensal "
                      "WHERE mes = %s ORDER BY horas_ocupadas DESC", (mes,))
    for l in linhas or []:
        print(l)


# Mapeia cada opcao digitada no menu para a funcao correspondente
ACOES = {"1": agenda, "2": criar, "3": cancelar, "4": relatorio}

# Loop principal do menu interativo no terminal
while True:
    print("\n1-Agenda da sala  2-Criar reserva  3-Cancelar reserva  4-Relatorio mensal  0-Sair")
    op = input("> ")
    if op == "0":
        break
    # Executa a acao escolhida ou avisa se a opcao nao existir
    ACOES.get(op, lambda: print("Opcao invalida"))()
