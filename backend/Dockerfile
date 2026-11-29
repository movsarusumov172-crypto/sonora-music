FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1
WORKDIR /app
RUN apt-get update && apt-get install -y --no-install-recommends ffmpeg \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --create-home --uid 10001 music
COPY pyproject.toml ./
RUN pip install --no-cache-dir fastapi 'uvicorn[standard]' 'sqlalchemy>=2,<3' \
    'alembic>=1.14,<2' 'psycopg[binary]>=3.2,<4' 'redis>=5,<7' 'rq>=2,<3' \
    'httpx>=0.28,<1' 'pydantic-settings>=2,<3' 'python-multipart>=0.0.20,<1' \
    'yt-dlp[default,deno]>=2026.11.23,<2027' 'ytmusicapi==1.12.4'
COPY app ./app
COPY alembic.ini ./
COPY migrations ./migrations
USER music
CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000", "--no-access-log"]
