#!/usr/bin/env bash
# Sets up Rag Bag-AI on a fresh Ubuntu EC2 server with Docker already installed.
# Run it with:  bash setup.sh
set -euo pipefail

REPO=https://github.com/lechavez-qwee/ragbag-ai
APP="$HOME/ragbag-ai"
DOCKER="docker"; docker info >/dev/null 2>&1 || DOCKER="sudo docker"

[ -d "$APP" ] || git clone "$REPO" "$APP"
cd "$APP"

echo "==> Applying deployment fixes"
cat > /tmp/ragbag-deploy.patch <<'PATCH_END'
diff --git a/Dockerfile b/Dockerfile
index ab907fb..3b31fe2 100644
--- a/Dockerfile
+++ b/Dockerfile
@@ -2,13 +2,16 @@ FROM python:3.11-slim
 
 ENV PYTHONDONTWRITEBYTECODE=1 \
     PYTHONUNBUFFERED=1 \
-    PIP_NO_CACHE_DIR=1
+    PIP_NO_CACHE_DIR=1 \
+    PYTHONPATH=/app
 
 WORKDIR /app
 
 COPY pyproject.toml README.md ./
 COPY apps ./apps
 COPY libs ./libs
+COPY alembic.ini ./
+COPY alembic ./alembic
 
 RUN pip install --upgrade pip && pip install .
 
diff --git a/Dockerfile.web b/Dockerfile.web
index d92e9cc..35f87df 100644
--- a/Dockerfile.web
+++ b/Dockerfile.web
@@ -2,7 +2,8 @@ FROM python:3.11-slim
 
 ENV PYTHONDONTWRITEBYTECODE=1 \
     PYTHONUNBUFFERED=1 \
-    PIP_NO_CACHE_DIR=1
+    PIP_NO_CACHE_DIR=1 \
+    PYTHONPATH=/app
 
 WORKDIR /app
 
diff --git a/alembic/versions/20261229_000000_use_hnsw_vector_index.py b/alembic/versions/20261229_000000_use_hnsw_vector_index.py
new file mode 100644
index 0000000..be7070b
--- /dev/null
+++ b/alembic/versions/20261229_000000_use_hnsw_vector_index.py
@@ -0,0 +1,34 @@
+"""use hnsw vector index
+
+An ivfflat index created on an empty table has meaningless clusters, so with the default
+ivfflat.probes = 1 semantic search silently misses most rows. HNSW needs no training data.
+
+Revision ID: 20261229_000000
+Revises: 20260705_020000
+"""
+
+from __future__ import annotations
+
+from alembic import op
+
+
+revision = "20261229_000000"
+down_revision = "20260705_020000"
+branch_labels = None
+depends_on = None
+
+
+def upgrade() -> None:
+    op.execute("DROP INDEX IF EXISTS ix_document_chunks_embedding_vector")
+    op.execute(
+        "CREATE INDEX ix_document_chunks_embedding_vector "
+        "ON document_chunks USING hnsw (embedding_vector vector_cosine_ops)"
+    )
+
+
+def downgrade() -> None:
+    op.execute("DROP INDEX IF EXISTS ix_document_chunks_embedding_vector")
+    op.execute(
+        "CREATE INDEX ix_document_chunks_embedding_vector "
+        "ON document_chunks USING ivfflat (embedding_vector vector_cosine_ops) WITH (lists = 100)"
+    )
diff --git a/apps/api/app/integrations/caching/embedding_cache.py b/apps/api/app/integrations/caching/embedding_cache.py
index db6d31d..4209077 100644
--- a/apps/api/app/integrations/caching/embedding_cache.py
+++ b/apps/api/app/integrations/caching/embedding_cache.py
@@ -35,7 +35,7 @@ def _embedding_to_dict(result: EmbeddingBatchResult) -> dict:
         "dimensions": result.dimensions,
         "usage": {
             "prompt_tokens": result.usage.prompt_tokens,
-            "total_tokens": result.usage.total_tokens,
+            "total_cost_usd": result.usage.total_cost_usd,
         },
     }
 
@@ -51,6 +51,6 @@ def _embedding_from_dict(payload: dict) -> EmbeddingBatchResult:
         dimensions=payload["dimensions"],
         usage=EmbeddingBatchUsage(
             prompt_tokens=usage_payload.get("prompt_tokens"),
-            total_tokens=usage_payload.get("total_tokens"),
+            total_cost_usd=usage_payload.get("total_cost_usd"),
         ),
     )
diff --git a/apps/api/app/integrations/openai_chat.py b/apps/api/app/integrations/openai_chat.py
index cbee35f..ba0d854 100644
--- a/apps/api/app/integrations/openai_chat.py
+++ b/apps/api/app/integrations/openai_chat.py
@@ -56,6 +56,6 @@ class OpenAIChatProvider(ChatCompletionProvider):
 
         return AsyncOpenAI(
             api_key=settings.api_key.get_secret_value(),
-            base_url=settings.base_url,
+            base_url=settings.base_url or None,
             timeout=settings.timeout_seconds,
         )
diff --git a/apps/api/app/integrations/openai_embeddings.py b/apps/api/app/integrations/openai_embeddings.py
index 37b673f..48343ad 100644
--- a/apps/api/app/integrations/openai_embeddings.py
+++ b/apps/api/app/integrations/openai_embeddings.py
@@ -71,7 +71,7 @@ class OpenAIEmbeddingProvider(EmbeddingProvider):
 
         return AsyncOpenAI(
             api_key=settings.api_key.get_secret_value(),
-            base_url=settings.base_url,
+            base_url=settings.base_url or None,
             timeout=settings.timeout_seconds,
         )
 
diff --git a/apps/api/app/repositories/base.py b/apps/api/app/repositories/base.py
index 144b36b..3282741 100644
--- a/apps/api/app/repositories/base.py
+++ b/apps/api/app/repositories/base.py
@@ -7,7 +7,9 @@ from sqlalchemy.orm import DeclarativeBase, Mapped, mapped_column
 
 
 class Base(DeclarativeBase):
-    pass
+    # Fetch server-generated values (e.g. updated_at) during flush. Lazy loading them
+    # afterwards raises MissingGreenlet under the async engine.
+    __mapper_args__ = {"eager_defaults": True}
 
 
 class TimestampMixin:
diff --git a/apps/api/app/repositories/models.py b/apps/api/app/repositories/models.py
index 1ee3e20..a43f44e 100644
--- a/apps/api/app/repositories/models.py
+++ b/apps/api/app/repositories/models.py
@@ -73,8 +73,7 @@ class DocumentChunkModel(TimestampMixin, Base):
         Index(
             "ix_document_chunks_embedding_vector",
             "embedding_vector",
-            postgresql_using="ivfflat",
-            postgresql_with={"lists": 100},
+            postgresql_using="hnsw",
             postgresql_ops={"embedding_vector": "vector_cosine_ops"},
         ),
     )
diff --git a/apps/web/streamlit_app/components/badges.py b/apps/web/streamlit_app/components/badges.py
index 47fbc43..85a814f 100644
--- a/apps/web/streamlit_app/components/badges.py
+++ b/apps/web/streamlit_app/components/badges.py
@@ -75,6 +75,10 @@ def provider_badge(provider: str | None, model: str | None = None) -> str:
     return status_badge(label, tone="info")
 
 
+def render_provider_badge(provider: str | None, model: str | None = None) -> None:
+    html_block(provider_badge(provider, model))
+
+
 def chip(label: str) -> str:
     return f'<span class="chip">{escape(label)}</span>'
 
diff --git a/apps/web/streamlit_app/components/tables.py b/apps/web/streamlit_app/components/tables.py
index 3e947c2..e2bd2dd 100644
--- a/apps/web/streamlit_app/components/tables.py
+++ b/apps/web/streamlit_app/components/tables.py
@@ -5,12 +5,9 @@ import streamlit as st
 
 
 def render_data_table(df: pd.DataFrame, *, height: int | None = None) -> None:
-    st.dataframe(
-        df,
-        use_container_width=True,
-        hide_index=True,
-        height=height,
-    )
+    # Recent Streamlit versions reject height=None, so only pass it when set.
+    options = {} if height is None else {"height": height}
+    st.dataframe(df, use_container_width=True, hide_index=True, **options)
 
 
 def render_records_table(records: list[dict], *, height: int | None = None) -> None:
diff --git a/apps/web/streamlit_app/pages/02_Knowledge_Base.py b/apps/web/streamlit_app/pages/02_Knowledge_Base.py
index 29e6782..95d338b 100644
--- a/apps/web/streamlit_app/pages/02_Knowledge_Base.py
+++ b/apps/web/streamlit_app/pages/02_Knowledge_Base.py
@@ -85,8 +85,10 @@ with tab_upload:
                         metadata={"company": company, "document_type": document_type},
                         chunking={"strategy": "semantic", "max_chunk_size": "800"},
                     )
-                show_success(f"Uploaded {detail.filename}")
                 record_activity("Document uploaded", detail.document_id)
+                with loading("Indexing document..."):
+                    client.documents.index_document(detail.document_id)
+                show_success(f"Uploaded and indexed {detail.filename}")
             except Exception as exc:
                 handle_api_error(exc)
 
diff --git a/apps/web/streamlit_app/pages/04_Question_Answering.py b/apps/web/streamlit_app/pages/04_Question_Answering.py
index 5b8726d..257e44b 100644
--- a/apps/web/streamlit_app/pages/04_Question_Answering.py
+++ b/apps/web/streamlit_app/pages/04_Question_Answering.py
@@ -57,33 +57,37 @@ if submitted and question.strip():
                 result = client.qa.ask(query=question, mode=mode, top_k=top_k)
         record_activity("Question answered", question[:80])
         st.session_state.qa_messages.append({"role": "assistant", "content": result.answer})
+        st.session_state.qa_latest_result = result
+        st.rerun()
+    except Exception as exc:
+        handle_api_error(exc)
 
-        render_section_header("Latest Answer")
-        html_block(f'<div class="glass-card">{result.answer}</div>')
+# Rendered from session state so the answer and citations survive the rerun above.
+result = st.session_state.get("qa_latest_result")
+if result is not None:
+    render_section_header("Latest Answer")
+    html_block(f'<div class="glass-card">{result.answer}</div>')
 
-        badge_cols = st.columns(3)
-        with badge_cols[0]:
-            render_confidence_badge(result.confidence)
-        with badge_cols[1]:
-            render_provider_badge(result.llm_provider, result.llm_model)
-        with badge_cols[2]:
-            st.caption(f"Finish reason: {result.finish_reason or '—'}")
+    badge_cols = st.columns(3)
+    with badge_cols[0]:
+        render_confidence_badge(result.confidence)
+    with badge_cols[1]:
+        render_provider_badge(result.llm_provider, result.llm_model)
+    with badge_cols[2]:
+        st.caption(f"Finish reason: {result.finish_reason or '—'}")
 
-        with st.expander("Retrieved context", expanded=False):
-            if result.context_preview:
-                st.text_area("Context", result.context_preview, height=180, label_visibility="collapsed")
+    with st.expander("Retrieved context", expanded=False):
+        if result.context_preview:
+            st.text_area("Context", result.context_preview, height=180, label_visibility="collapsed")
 
-        with st.expander("Retrieval metadata", expanded=False):
-            st.json(
-                {
-                    "mode": result.retrieval.mode,
-                    "query": result.retrieval.query,
-                    "total_candidates": result.retrieval.total_candidates,
-                    "confidence": format_percent(result.confidence),
-                }
-            )
+    with st.expander("Retrieval metadata", expanded=False):
+        st.json(
+            {
+                "mode": result.retrieval.mode,
+                "query": result.retrieval.query,
+                "total_candidates": result.retrieval.total_candidates,
+                "confidence": format_percent(result.confidence),
+            }
+        )
 
-        render_citation_accordion(result.citations)
-        st.rerun()
-    except Exception as exc:
-        handle_api_error(exc)
+    render_citation_accordion(result.citations)
diff --git a/docker-compose.prod.yml b/docker-compose.prod.yml
index f15c101..37b108c 100644
--- a/docker-compose.prod.yml
+++ b/docker-compose.prod.yml
@@ -1,14 +1,14 @@
-version: "3.9"
-
 services:
   api:
     build:
       context: .
       dockerfile: Dockerfile
+    # Apply database migrations before serving traffic.
+    command: sh -c "alembic upgrade head && exec uvicorn apps.api.app.main:app --host 0.0.0.0 --port 8000"
     env_file:
       - .env
     ports:
-      - "8000:8000"
+      - "127.0.0.1:8000:8000"
     depends_on:
       postgres:
         condition: service_healthy
diff --git a/pyproject.toml b/pyproject.toml
index 5c11eec..5cc4846 100644
--- a/pyproject.toml
+++ b/pyproject.toml
@@ -26,7 +26,7 @@ dependencies = [
     "python-multipart>=0.0.9,<1.0",
     "python-docx>=1.1,<2.0",
     "redis>=5.0,<6.0",
-    "sqlalchemy>=2.0,<3.0",
+    "sqlalchemy[asyncio]>=2.0,<3.0",
     "streamlit>=1.37,<2.0",
     "plotly>=5.22,<6.0",
     "structlog>=24.1,<25.0",
PATCH_END
if git apply --reverse --check /tmp/ragbag-deploy.patch 2>/dev/null; then
  echo "    already applied"
else
  git apply /tmp/ragbag-deploy.patch
fi

if [ ! -f .env ]; then
  echo "==> Creating .env with random passwords"
  read -rsp "Paste your OpenAI API key (it stays hidden), then press Enter: " KEY; echo
  [ -n "$KEY" ] || { echo "No key entered. Run the script again."; exit 1; }
  ADMIN_PW=$(openssl rand -hex 8)
  umask 077
  grep -vE '^(POSTGRES_PASSWORD|LLM_API_KEY|LLM_BASE_URL|AUTH_JWT_SECRET|AUTH_USERS|AUTH_API_KEYS)=' \
    infra/aws/env.prod.example > .env.tmp
  {
    echo "POSTGRES_PASSWORD=$(openssl rand -hex 24)"
    echo "LLM_API_KEY=$KEY"
    echo "AUTH_JWT_SECRET=$(openssl rand -hex 32)"
    echo "AUTH_USERS=admin:$ADMIN_PW:admin"
    echo "AUTH_API_KEYS=$(openssl rand -hex 24):admin:admin"
  } >> .env.tmp
  mv .env.tmp .env
fi

echo "==> Building and starting (the first build takes a few minutes)"
$DOCKER compose -f docker-compose.prod.yml up -d --build

echo "==> Waiting for the dashboard"
for _ in $(seq 60); do
  curl -fs http://127.0.0.1:8501/_stcore/health >/dev/null 2>&1 && break
  sleep 3
done
$DOCKER compose -f docker-compose.prod.yml ps
curl -fsS http://127.0.0.1:8000/v1/health/ready; echo

IP=$(curl -fs https://checkip.amazonaws.com || echo YOUR_PUBLIC_IP)
echo
echo "Open:      http://$IP:8501"
echo "Username:  admin"
echo "Password:  $(sed -n 's/^AUTH_USERS=admin:\([^:]*\):admin$/\1/p' .env)"
