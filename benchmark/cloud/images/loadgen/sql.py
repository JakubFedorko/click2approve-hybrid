"""Fallback SQL runner for rep.sh (PyMySQL), used if the MariaDB client cannot log in to MySQL 8.4.

Usage: python3 sql.py "<statement>"   (connection from DB_HOST, DB_USER, DB_NAME, MYSQL_PWD)
Prints result rows tab-separated. TLS with certificate check first, then TLS without the check
(the local MySQL container in a smoke test has a self-signed certificate).
"""
import os
import ssl
import sys

import pymysql


def connect(verify):
    context = ssl.create_default_context(cafile="/etc/ssl/certs/ca-certificates.crt")
    if not verify:
        context.check_hostname = False
        context.verify_mode = ssl.CERT_NONE
    return pymysql.connect(host=os.environ["DB_HOST"], user=os.environ["DB_USER"], password=os.environ["MYSQL_PWD"],
                           database=os.environ["DB_NAME"], ssl=context, connect_timeout=20, autocommit=True)


try:
    conn = connect(True)
except Exception:  # noqa: BLE001 - any TLS/verification problem: retry without the certificate check
    conn = connect(False)
with conn.cursor() as cur:
    cur.execute(sys.argv[1])
    if cur.description:
        for row in cur.fetchall():
            print("\t".join(str(v) for v in row))
conn.close()
