# k6 of the same version as the local benchmark, plus the tools rep.sh needs (curl/jq for the mock,
# a MySQL client to confirm the synthetic users as run.ps1 does). run-cloud.ps1 copies the k6 scripts
# common.js, seed.js and load.js unchanged from benchmark/k6 into scripts/ before building.
FROM grafana/k6:1.7.1
USER root
RUN apk add --no-cache bash curl jq mariadb-client mariadb-connector-c ca-certificates python3 py3-pymysql
COPY scripts/ /scripts/
# Scripts may have been written on Windows.
RUN sed -i 's/\r$//' /scripts/*.sh /scripts/*.js /scripts/*.py
ENTRYPOINT []
CMD ["/bin/bash", "/scripts/rep.sh"]
