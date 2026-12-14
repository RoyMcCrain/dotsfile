#!/usr/bin/env bash

if [[ -z "${FIRECRAWL_ENV_ID:-}" ]]; then
	exec firecrawl "$@"
fi

if [[ ! "$FIRECRAWL_ENV_ID" =~ ^[a-zA-Z0-9_-]+$ ]]; then
	printf '%s\n' 'firecrawl-cli: FIRECRAWL_ENV_ID must be a single valid environment ID' >&2
	exit 2
fi

unset FIRECRAWL_API_KEY
exec op run --environment "$FIRECRAWL_ENV_ID" -- firecrawl "$@"
