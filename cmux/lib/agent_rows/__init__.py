"""agent_rows: Claude sessions as cmux sidebar rows (Palmface's cmux layer).

Awake rows are plain cmux workspaces running claude natively; only a sleeping row runs this
code (the card). Sleep happens only when the CLI is called: nothing in this package puts a
session to sleep on its own (no clock, no rule, no cap).
"""
VERSION = "0.1"
