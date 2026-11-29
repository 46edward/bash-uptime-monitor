# Мониторинг сайтов

Консольная утилита написанная на Bash которая мониторит сайты: DNS, TCP-порт, HTTP-код, время ответа и срок SSL-сертификата. Также ведет историю и отслеживает падение и восстановление сайтов, а еще постоянный мониторинг в фоне каждые 60 секунд.

## Список комманд

```bash
./uptime-monitor.sh check     # Разовая проверка сайтов
./uptime-monitor.sh watch     # Проверка каждые 60 секунд в цикле
./uptime-monitor.sh status    # Текущее состояние
./uptime-monitor.sh history   # История проверок и восстановлений
```

Запуск каждые 60 секунд черек cron:
В редакторе расписания ```crontab -e``` добавь:
```bash
* * * * * cd /path/to/bash-uptime-monitor && ./uptime-monitor.sh check >/dev/null 2>&1
```

Пример работы комманды ```./uptime-monitor.sh check```:
```bash
---------- UPTIME MONITOR ----------

example.com            UP       200
github.com             UP       200
myserver.local         IS_DOWN  DSN_FAIL

Response time:
example.com            0.931189s
github.com             5.004159000 0.000s

SSL cetrificate days left:
example.com            85 days
github.com             59 days

ALERT:
myserver.local is unavailable. (DSN failed)
```
