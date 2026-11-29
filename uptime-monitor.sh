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

check_ssl_days(){
    local host="$1"
    local port="$2"

    local end_raw
    local end_date
    local end_epoch
    local now_epoch=""

    end_raw="$(echo | openssl s_client -servername "$host" -connect "${host}:${port}" 2>/dev/null \ | openssl x509 -noout -enddate 2>/dev/null || true)"
    end_date="${end_raw#notAfter=}"
    [[ -z "$end_date" ]] && { echo ""; return 0; }

    if [[ "$(uname -s)" == "Darwin" ]]; then
        end_epoch="$(date -j -f "%b %d %H:%M:%S %Y %Z" "$end_date" +%s 2>/dev/null || true)"
    fi

    [[ -z "$end_epoch" ]] && { echo ""; return 0; }
    now_epoch="$(date +%s)"

    echo $(( (end_epoch - now_epoch) / (60 * 60 * 24) ))

}

cmd_check(){

    local status_lines=()
    local alert_lines=()
    local time_lines=()
    local ssl_lines=()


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

            if ! check_dsn "$host"; then
                detail="DNS_FAIL"
                alert_lines+=("$host is unavalible. (DNS fail)")
            elif ! check_tsp "$host" "$port"; then
                detail="PORT_CLOSED"
                alert_lines+=("$host is unavalible. (TCP $port is closed)")
            else
                if [[ "$target" == https://* || "$port" == "443" ]]; then
                    local ssl_days
                    ssl_days="$(check_ssl_days "$host" "$port")"
                    if [[ -n "$ssl_days" ]]; then
                        ssl_lines+=("$(printf "%-22s %s days" "$host" "$ssl_days")")
                        if [[ "$ssl_days" -le 14 ]]; then
                            alert_lines+=("$host SSL certificate be out in $ssl_days days!!!")
                        fi
                    fi
                fi
            fi
            local curl_out http_code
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

    if [[ "${#ssl_lines[@]}" -gt 0 ]]; then
        echo ""
        echo "SSL cetrificate days left:"
        for row in "${ssl_lines[@]}"; do 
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


