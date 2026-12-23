FROM python:3.13-alpine
WORKDIR /app
COPY server.py page.html ./
USER nobody
EXPOSE 8080
CMD ["python", "-u", "server.py"]
