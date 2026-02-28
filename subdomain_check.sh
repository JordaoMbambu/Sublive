#!/bin/bash
# ============================================================
#  Subdomain Alive Checker
#  Checks which subdomains from a list are alive and reachable.
#  Usage: bash subdomain_check.sh <subdomains.txt>
# ============================================================

set -euo pipefail

# -- Colors --
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

# -- Configuration --
PARALLEL=30
TIMEOUT=7
USER_AGENT="Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36"

# -- Arguments --
if [[ $# -lt 1 ]]; then
    echo -e "${RED}[!] Missing argument${NC}"
    echo "Usage: bash subdomain_check.sh <subdomains.txt>"
    exit 1
fi

INPUT="$1"

if [[ ! -f "$INPUT" ]]; then
    echo -e "${RED}[!] File not found: '$INPUT'${NC}"
    exit 1
fi

# -- Output directory --
TIMESTAMP=$(date +%Y%m%d_%H%M%S)
DIR="$(dirname "$INPUT")/results_${TIMESTAMP}"
mkdir -p "$DIR"

VALID="$DIR/valid.txt"
ERRORS="$DIR/errors.txt"
DEAD="$DIR/dead.txt"
ALL="$DIR/all_results.csv"

> "$VALID"
> "$ERRORS"
> "$DEAD"
echo "domain,code,status,title,redirect" > "$ALL"

TOTAL=$(grep -cve '^\s*$' "$INPUT" | tr -d ' ')

echo -e "\n${CYAN}============================================================${NC}"
echo -e "${CYAN}  Subdomain Alive Checker — Scanning $TOTAL domains (x$PARALLEL)${NC}"
echo -e "${CYAN}============================================================${NC}\n"

# -- Core check function --
check_domain() {
    local raw="$1"

    # Clean input: strip wildcards, whitespace, lowercase
    local domain
    domain=$(echo "$raw" | sed 's/^\*\.//;s/^[[:space:]]*//;s/[[:space:]]*$//' | tr '[:upper:]' '[:lower:]')
    [[ -z "$domain" || "$domain" == *"*"* ]] && return

    # Use a unique temp file per process to avoid race conditions
    local tmpfile
    tmpfile=$(mktemp /tmp/dc_body.XXXXXX)

    # Try HTTPS first, fall back to HTTP
    local result code effective
    result=$(curl -sSk -L --max-time "$TIMEOUT" --connect-timeout 4 \
        -o "$tmpfile" \
        -w "%{http_code}|%{url_effective}" \
        -H "User-Agent: $USER_AGENT" \
        "https://$domain" 2>/dev/null) || true

    code=$(echo "$result" | cut -d'|' -f1)
    effective=$(echo "$result" | cut -d'|' -f2)

    if [[ "$code" == "000" ]]; then
        result=$(curl -sSk -L --max-time "$TIMEOUT" --connect-timeout 4 \
            -o "$tmpfile" \
            -w "%{http_code}|%{url_effective}" \
            -H "User-Agent: $USER_AGENT" \
            "http://$domain" 2>/dev/null) || true
        code=$(echo "$result" | cut -d'|' -f1)
        effective=$(echo "$result" | cut -d'|' -f2)
    fi

    # Extract page title
    local title
    title=$(grep -oP '<title[^>]*>\K[^<]+' "$tmpfile" 2>/dev/null | head -1 | cut -c1-60) || true
    rm -f "$tmpfile"

    # Classify result
    if [[ "$code" == "000" ]]; then
        echo "$domain" >> "$DEAD"
        printf "${RED}  [DEAD]  %-50s  no response${NC}\n" "$domain"
        echo "$domain,$code,DEAD,," >> "$ALL"
    elif [[ "$code" =~ ^[23] ]]; then
        echo "$domain|$code|$title|$effective" >> "$VALID"
        printf "${GREEN}  [ALIVE] %-50s  [%s] %s${NC}\n" "$domain" "$code" "$title"
        echo "$domain,$code,VALID,\"$title\",\"$effective\"" >> "$ALL"
    else
        echo "$domain|$code|$title" >> "$ERRORS"
        printf "${YELLOW}  [ERROR] %-50s  [%s] %s${NC}\n" "$domain" "$code" "$title"
        echo "$domain,$code,ERROR,\"$title\",\"$effective\"" >> "$ALL"
    fi
}

export -f check_domain
export TIMEOUT VALID ERRORS DEAD ALL USER_AGENT RED GREEN YELLOW NC

# -- Parallel execution --
if command -v xargs &>/dev/null; then
    grep -ve '^\s*$' "$INPUT" | xargs -P "$PARALLEL" -I {} bash -c 'check_domain "$@"' _ {}
else
    while IFS= read -r line; do
        check_domain "$line" &
        while [[ $(jobs -rp | wc -l) -ge $PARALLEL ]]; do sleep 0.1; done
    done < <(grep -ve '^\s*$' "$INPUT")
    wait
fi

# -- Summary --
VALID_C=$(wc -l < "$VALID")
ERR_C=$(wc -l < "$ERRORS")
DEAD_C=$(wc -l < "$DEAD")

echo ""
echo -e "${CYAN}============================================================${NC}"
echo -e "${GREEN}  [ALIVE] Reachable (2XX/3XX) : $VALID_C${NC}"
echo -e "${YELLOW}  [ERROR] HTTP errors (4XX/5XX): $ERR_C${NC}"
echo -e "${RED}  [DEAD]  Unreachable          : $DEAD_C${NC}"
echo -e "${CYAN}============================================================${NC}"
echo ""
echo -e "  Results saved to: ${BOLD}$DIR/${NC}"
echo -e "    ${GREEN}valid.txt${NC}        Subdomains responding with 2XX/3XX"
echo -e "    ${YELLOW}errors.txt${NC}       Subdomains returning HTTP errors"
echo -e "    ${RED}dead.txt${NC}         Unreachable subdomains (timeout/DNS)"
echo -e "    ${CYAN}all_results.csv${NC}  Full results in CSV format"
echo ""
