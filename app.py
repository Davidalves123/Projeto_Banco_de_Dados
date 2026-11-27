"""Casca em Python (psycopg, sem ORM). NENHUMA regra de negocio aqui: o banco valida tudo."""
import psycopg
from datetime import date

# Conecta com a role restrita (so EXECUTE nas functions e SELECT nas views)
conn = psycopg.connect("host=localhost dbname=reservas_db user=app_reservas password=app123")


def executar(sql, params=()):
    """Executa o SQL; se o banco recusar (RAISE EXCEPTION), apenas repassa a mensagem."""
    try:
        with conn.cursor() as cur:
            cur.execute(sql, params)
            linhas = cur.fetchall() if cur.description else []
        conn.commit()
        return linhas
    except psycopg.Error as e:
        conn.rollback()
        print("ERRO DO BANCO:", e.diag.message_primary)
        return None


def agenda():
    sala = input("ID da sala: ")
    dia = input("Dia (AAAA-MM-DD, Enter = hoje): ") or str(date.today())
    linhas = executar("SELECT reserva_id, inicio, fim, usuario, num_participantes, status "
                      "FROM v_agenda_dia WHERE sala_id = %s AND dia = %s ORDER BY inicio",
                      (sala, dia))
    for l in linhas or []:
        print(l)
    if linhas == []:
        print("Nenhuma reserva.")


def criar():
    sala = input("ID da sala: ")
    usuario = input("ID do usuario: ")
    inicio = input("Inicio (AAAA-MM-DD HH:MM): ")
    fim = input("Fim    (AAAA-MM-DD HH:MM): ")
    pessoas = input("Participantes: ")
    r = executar("SELECT criar_reserva(%s, %s, %s::timestamptz, %s::timestamptz, %s)",
                 (sala, usuario, inicio, fim, pessoas))
    if r is not None:
        print("Reserva criada, ID:", r[0][0])


def cancelar():
    r = executar("SELECT cancelar_reserva(%s)", (input("ID da reserva: "),))
    if r is not None:
        print("Reserva cancelada.")


def relatorio():
    mes = input("Mes (AAAA-MM): ")
    linhas = executar("SELECT sala, total_reservas, horas_ocupadas FROM mv_ocupacao_mensal "
                      "WHERE mes = %s ORDER BY horas_ocupadas DESC", (mes,))
    for l in linhas or []:
        print(l)


ACOES = {"1": agenda, "2": criar, "3": cancelar, "4": relatorio}
while True:
    print("\n1-Agenda da sala  2-Criar reserva  3-Cancelar reserva  4-Relatorio mensal  0-Sair")
    op = input("> ")
    if op == "0":
        break
    ACOES.get(op, lambda: print("Opcao invalida"))()
