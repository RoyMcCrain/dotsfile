#!/usr/bin/env bash

if [[ -z "${FIRECRAWL_ENV_ID:-}" ]]; then
	exec firecrawl "$@"
fi

if [[ ! "$FIRECRAWL_ENV_ID" =~ ^[a-zA-Z0-9_-]+$ ]]; then
	printf '%s\n' 'firecrawl-cli: FIRECRAWL_ENV_ID must be a single valid environment ID' >&2
	exit 2
fi

unset FIRECRAWL_API_KEY DEVIN_API_KEY OPEN_ROUTER_API_KEY OPEN_ROUTER_MANAGEMENT_KEY
if [[ -n "${FIRECRAWL_OP_ACCOUNT:-}" ]]; then
	exec op run --environment "$FIRECRAWL_ENV_ID" --account="$FIRECRAWL_OP_ACCOUNT" -- firecrawl "$@"
fi
exec op run --environment "$FIRECRAWL_ENV_ID" -- firecrawl "$@"
