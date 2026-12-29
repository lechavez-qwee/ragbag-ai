"""use hnsw vector index

An ivfflat index created on an empty table has meaningless clusters, so with the default
ivfflat.probes = 1 semantic search silently misses most rows. HNSW needs no training data.

Revision ID: 20261229_000000
Revises: 20260705_020000
"""

from __future__ import annotations

from alembic import op


revision = "20261229_000000"
down_revision = "20260705_020000"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.execute("DROP INDEX IF EXISTS ix_document_chunks_embedding_vector")
    op.execute(
        "CREATE INDEX ix_document_chunks_embedding_vector "
        "ON document_chunks USING hnsw (embedding_vector vector_cosine_ops)"
    )


def downgrade() -> None:
    op.execute("DROP INDEX IF EXISTS ix_document_chunks_embedding_vector")
    op.execute(
        "CREATE INDEX ix_document_chunks_embedding_vector "
        "ON document_chunks USING ivfflat (embedding_vector vector_cosine_ops) WITH (lists = 100)"
    )
