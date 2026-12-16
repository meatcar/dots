# Private modules stay out of public CI

CI may check private modules, but only where the public cannot read them or anything derived from them, such as logs, caches, or artifacts. This repo is public, so its CI checks only the public configuration, and private modules get checked by local builds or by CI that stays private end to end.
