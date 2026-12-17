"""python -m ragstack.ingest の入口（ingest イメージの ENTRYPOINT）。"""

import sys

from .cli import main

sys.exit(main())
