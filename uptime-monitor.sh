#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="${CONFIG_FILE:-$SCRIPT_DIR/config/targets.conf}"
DATA_DIR="${DATA_DIR:-$SCRIPT_DIR/data}"
STATE_FILE="$DATA_DIR/state.tsv"
HISTORY_FILE="$DATA_DIR/history.log"
ALERT_FILE="$DATA_DIR/alerts.log"
ALERT_CMD="${ALERT_CMD:-}"



mkdir -p "$DATA_DIR"
touch "$STATE_FILE" "$HISTORY_FILE" "$ALERT_FILE"

if [[ -f "$SCRIPT_DIR/config/telegram.env" ]]; then
    set -a
    # shellcheck disable=SC1091
    source "$SCRIPT_DIR/config/telegram.env"
    set +a
fi

show_help(){

cat << 'HELP'
./uptime-monitor.sh <command>

commands:
    check      Run single uptime check / Выполнить разовую проверку 
    watch      Run check every 60s / Выполнять проверку каждые 60 секунд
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

    local end_raw=""
    local end_date=""
    local end_epoch=""
    local now_epoch=""

    end_raw="$(echo | openssl s_client -servername "$host" -connect "${host}:${port}" </dev/null 2>/dev/null | openssl x509 -noout -enddate 2>/dev/null || true)"
    end_date="${end_raw#notAfter=}"
    [[ -z "$end_date" ]] && { echo ""; return 0; }

    if [[ "$(uname -s)" == "Darwin" ]]; then
        end_epoch="$(date -j -f "%b %d %H:%M:%S %Y %Z" "$end_date" +%s 2>/dev/null || true)"
    fi

    [[ -z "$end_epoch" ]] && { echo ""; return 0; }
    now_epoch="$(date +%s)"

    echo $(( (end_epoch - now_epoch) / (60 * 60 * 24) ))

}

get_prev_state_field(){
    local host="$1"
    local col_index="$2"

    awk -F'\t' -v h="$host" -v c="$col_index" '$1 == h { print $c; found=1; exit } END { if (!found) print "" }' "$STATE_FILE"
}

upsert_state(){
    local host="$1"
    local status="$2"
    local detail="$3"
    local down_since="$4"
    local ts="$5"
    local tmp_file="${STATE_FILE}.tmp"

    {
        awk -F'\t' -v h="$host" '$1 != h && NF > 0 {print $0}' "$STATE_FILE" 
        printf "%s\t%s\t%s\t%s\t%s\n" "$host" "$status" "$detail" "$down_since" "$ts"
    } > "$tmp_file"

    mv "$tmp_file" "$STATE_FILE"

}

send_telegram(){
    local msg="$1"
    local token="${TG_BOT_TOKEN:-}"
    local chat_id="${TG_CHAT_ID:-}"

    if [[ -z "$token" || -z "$chat_id" ]]; then
        return 0
    fi

    curl -sS -X POST "https://api.telegram.org/bot${token}/sendMessage" \
        --data-urlencode "chat_id=${chat_id}" \
        --data-urlencode "text=${msg}" >/dev/null 2>&1 || true
}

send_alert(){
    local msg="$1"
    local ts
    ts="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
    printf "%s | %s\n" "$ts" "$msg" >> "$ALERT_FILE"

    send_telegram "[$ts] $msg"

    if [[ -n "$ALERT_CMD" ]]; then
        "$ALERT_CMD" "$msg" >/dev/null 2>&1 || true
    fi
}

cmd_check(){

    local status_lines=()
    local alert_lines=()
    local recovery_lines=()
    local time_lines=()
    local ssl_lines=()


    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -z "$line" || "$line" == \#* ]] && continue
        read -r target port <<< "$line"
        port="${port:-443}"
    
        local host
        host="$(extract_host "$target")"

        local prev_status prev_down_since
        prev_status="$(get_prev_state_field "$host" 2)"
        prev_down_since="$(get_prev_state_field "$host" 4)"
        prev_down_since="${prev_down_since:-0}"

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
            

            local curl_out=""
            local http_code="000"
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

        local now_ts now_epoch new_down_since
        now_ts="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
        now_epoch="$(date +%s)"

        local resp_logged="-"
        if [[ "$status" == "UP" ]]; then
            resp_logged="${resp_time}s"
            new_down_since="0"

            if [[ "$prev_status" == "IS_DOWN" ]]; then
                local down_time_sec=0
                if [[ $prev_down_since -gt 0 ]]; then
                    down_time_sec=$(( now_epoch - prev_down_since ))
                fi
                local req_msg="RECOVERY: $host is back UP (downtime: ${down_time_sec}s)"
                recovery_lines+=("$req_msg")
                send_alert "$req_msg"
                printf "%s | %s\n" "$now_ts" "$req_msg" >> "$HISTORY_FILE"
            fi
        else 
            if [[ "$prev_status" == "IS_DOWN" && "$prev_down_since" -gt 0 ]]; then
                new_down_since="$prev_down_since"
            else
                new_down_since="$now_epoch"
            fi

            if [[ "$prev_status" != "IS_DOWN" ]]; then
                send_alert "DOWN: $host ($detail)"
            fi
        fi

        upsert_state "$host" "$status" "$detail" "$new_down_since" "$now_ts"
        printf "%-20s | %-20s | %-7s | %-11s | %s\n" \
                "$now_ts" "$host" "$status" "$detail" "$resp_logged" >> "$HISTORY_FILE"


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

    if [[ "${#recovery_lines[@]}" -gt 0 ]]; then
        echo ""
        echo "RECOVERY:"
        for msg in "${recovery_lines[@]}"; do 
            echo "$msg"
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

cmd_watch(){
    echo "Starting monitor every 60s. Pres ^+C to stop"
    while true; do
        cmd_check
        sleep 60
    done
}

cmd_status(){
    echo " -- STATUS -- "
    if [[ ! -s "$STATE_FILE" ]]; then
    echo "No status. Run: ./uptime-monitor.sh check"
    return 0
    fi 
    column -t -s $'\t' "$STATE_FILE"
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
    watch)
        cmd_watch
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


