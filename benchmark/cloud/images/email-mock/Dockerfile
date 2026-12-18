# The benchmark e-mail mock: run-cloud.ps1 copies ../../../email-mock/server.py next to this file
# before building. Same base image as in benchmark/compose/*.yaml; serve_nodelay.py runs server.py's
# handler unchanged, but with TCP_NODELAY (see there why).
FROM python:3.12-alpine
WORKDIR /app
COPY server.py serve_nodelay.py /app/
EXPOSE 8080
CMD ["python", "-u", "/app/serve_nodelay.py"]
