FROM python:3.13-slim
RUN useradd --system --create-home --uid 10001 updates \
    && mkdir -p /data && chown updates /data
COPY speaktext_update_server.py /app/
USER updates
ENV DATA_DIR=/data PORT=8080
VOLUME /data
EXPOSE 8080
HEALTHCHECK CMD python -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8080/healthz', timeout=5)"
CMD ["python", "/app/speaktext_update_server.py"]
