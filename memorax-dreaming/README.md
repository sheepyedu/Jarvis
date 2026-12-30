# DreamLite for Jarvis

The desktop edition keeps the evidence writer, local catalogue, SQLite store and scope checks. The host in `connectors/jarvis_connectors/dreamhost` binds each project to MaterialStore revisions, stages publications in RAM and uses a request/reply pipe to Swift. Only Swift invokes the configured desktop model.

See [Deep reading](../docs/PROJECT_RESEARCH.md) for the desktop workflow. The old standalone engine, transport clients, external sharing and associated command lines are historical. Use the v1.06 tree for the frozen experiments. [Plan A](../docs/PLAN_A.md) documents the offline comparison on this branch.
