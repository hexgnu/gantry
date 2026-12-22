#!/bin/sh
cd "$(git rev-parse --show-toplevel)" && cp tools/pre-push .git/hooks/pre-push && chmod +x .git/hooks/pre-push && echo 'pre-push hook installed'
