FROM python:3.12-slim
RUN pip install --no-cache-dir pychromecast==14.0.10
COPY hub.py /app/hub.py
CMD ["python", "-u", "/app/hub.py"]
