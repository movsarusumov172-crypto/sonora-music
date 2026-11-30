"""playlist share token

Revision ID: 5d2e8a71c0b4
Revises: cf1cebfcefd4
Create Date: 2026-11-30 12:00:00.000000

"""

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op

# revision identifiers, used by Alembic.
revision: str = "5d2e8a71c0b4"
down_revision: str | Sequence[str] | None = "cf1cebfcefd4"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    """Upgrade schema."""
    op.add_column("playlists", sa.Column("share_token", sa.String(length=32), nullable=True))
    op.create_index("ix_playlists_share_token", "playlists", ["share_token"], unique=True)


def downgrade() -> None:
    """Downgrade schema."""
    op.drop_index("ix_playlists_share_token", table_name="playlists")
    op.drop_column("playlists", "share_token")
