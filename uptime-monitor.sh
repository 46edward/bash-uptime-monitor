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


cmd_check(){
    echo "Running check using $CONFIG_FILE:"
    while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -z "$line" || "$line" == \#* ]] && continue
    read -r target port <<< "$line"
    port="${port:-443}"
    echo "Target $target | Port $port"
    done < "$CONFIG_FILE"
}

cmd_status(){
    echo " -- STATUS -- "
    if [[ ! -s "$STATE_FILE" ]]; then
    echo "No status..."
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


