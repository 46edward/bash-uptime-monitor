#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="${CONFIG_FILE:-$SCRIPT_DIR/config/targets.conf}"
DATA_DIR="${DATA_DIR:-$SCRIPT_DIR/data}"
STATE_FILE="$DATA_DIR/state.tsv"
HISTORY_FILE="$DATA_DIR/history.log"

mkdir -p "$DATA_DIR"
touch "$STATE_FILE" "$HISTORY_FILE"


show_help(){

cat << 'HELP'
./uptime-monitor.sh <command>

commands:
    check      Run single uptime check / Выполнить разовую проверку 
    status     Show latest status / Показать последний статус
    history    Show history log / Показать журнал историй
    help       Show help message / Показать справочное сообщение
HELP
}

extract_host(){
    local raw="$1"
    local host="${raw#http://}"
    host="${host#https://}"
    host="${host%%/*}"
    host="${host%%:*}"
    echo "$host"
}

check_dsn(){
    local host="$1"
    local ip
    ip="$(dig +short "$host" | grep -E '^[0-9]+\.' | head -n 1 || true)"
    [[ -n "$ip" ]]
}

check_tsp(){
    local host="$1"
    local port="$2"
    if [[ "$(uname -s)" == "Darwin" ]]; then
    nc -z -G 3 "$host" "$port" >/dev/null 2>&1
    else
    nc -z -w 3 "$host" "$port" >/dev/null 2>&1
    fi
}

cmd_check(){

    local status_lines=()
    local alert_lines=()
    local time_lines=()


    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -z "$line" || "$line" == \#* ]] && continue
        read -r target port <<< "$line"
        port="${port:-443}"
    
        local host
        host="$(extract_host "$target")"

        local status="IS_DOWN"
        local detail="UNKNOWN"
        local resp_time="-"

        if ! check_dsn "$host"; then
            detail="DSN_FAIL"
            alert_lines+=("$host is unavailable. (DSN failed)")
        elif ! check_tsp "$host" "$port"; then
            detail="PORT_CLOSED"
            alert_lines+=("$host is unavailable. (TSP port $port closed)")
        else
            local curl_out 
            local http_code
            curl_out="$(curl -sSL -o /dev/null --max-time 5 -w "%{http_code} %{time_total}" "$target" 2>/dev/null || echo "000 0.000")"

            read -r http_code resp_time <<< "$curl_out"

            if [[ "$http_code" -ge 200 && "$http_code" -lt 400 ]]; then
                status="UP"
                detail="$http_code"
            elif [[ "$http_code" == "000" ]]; then
                detail="TIMEOUT"
                alert_lines+=("$host is unavalible. (HTTP timeout)")
            else 
                detail="HTTP_$http_code"
                alert_lines+=("$host returned HTTP $http_code")
            fi
        fi

    status_lines+=("$(printf "%-22s %-8s %s" "$host" "$status" "$detail")")
    if [[ "$status" == "UP" ]]; then
        time_lines+=("$(printf "%-22s %ss" "$host" "$resp_time")")
    fi
    done < "$CONFIG_FILE"

    echo "---------- UPTIME MONITOR ----------"
    echo ""
    for row in "${status_lines[@]}"; do
        echo "$row"
    done

    if [[ "${#time_lines[@]}" -gt 0 ]]; then
        echo ""
        echo "Response time:"
        for row in "${time_lines[@]}"; do 
            echo "$row"
        done
    fi

    if [[ "${#alert_lines[@]}" -gt 0 ]]; then
        echo ""
        echo "ALERT:"
        for msg in "${alert_lines[@]}"; do 
            echo "$msg"
        done
    fi

    echo ""
    echo "--------------------------"
}

cmd_status(){
    echo " -- STATUS -- "
    if [[ ! -s "$STATE_FILE" ]]; then
    echo "No status. Run: ./uptime-monitor.sh check"
    return 0
    fi 
    cat "$STATE_FILE"
}


cmd_history(){
    echo " -- CHECK HISTORY -- "
    if [[ ! -s "$HISTORY_FILE" ]]; then
    echo "History is empty."
    return 0
    fi
    tail -n 30 "$HISTORY_FILE" 
}

COMMAND="${1:-help}"

case "$COMMAND" in
    check)
        cmd_check
        ;;
    status)
        cmd_status
        ;;
    history)
        cmd_history
        ;;
    help|-h|--help)
        show_help
        ;;
        *)
        echo "Unknown command: $COMMAND" >&2
        show_help
        exit 1
        ;;
esac


