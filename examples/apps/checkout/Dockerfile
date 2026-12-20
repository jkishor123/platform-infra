FROM python:3.13-alpine3.22
# Non-root, no pip packages, no writable app directory (the pod's root filesystem is read-only).
COPY --chown=0:0 app.py /app/app.py
USER 10001:10001
ENV PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1
EXPOSE 8080
ENTRYPOINT ["python", "/app/app.py"]
