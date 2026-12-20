# Run only as /bin/bash --noprofile --norc fixture.sh in a fresh directory.
set -eu
if [[ -p status-steps ]]; then
    exec /usr/bin/python3 "$(dirname "$0")/status_test.py" --integration-child
fi
if [[ -S status-driver ]]; then
    exec /usr/bin/python3 "$(dirname "$0")/status_test.py" --child
fi
stty -echo -icanon min 1 time 0
printf '%s %s\n' "$$" "$PPID" > identities
printf 'READY\r\n'
while IFS= read -r -n1 key; do
    case "$key" in
        F)
            printf '\033[2J\033[HBEGIN'
            if [[ -f pause ]]; then
                for ((j=0; j<400; j++)); do
                    [[ -f continue ]] && break
                    sleep 0.025
                done
                [[ -f continue ]] || exit 2
            fi
            # Keep output in flight across the detach.
            for ((i=0; i<20; i++)); do
                printf '\033[2;1Hframe %02d' "$i"
                sleep 0.05
            done
            printf '\033[?1049hALT\033[?1049l\033[3;1He\314\201 \347\225\214\033[4;1HDONE'
            [[ ! -f pause ]] || touch finished
            ;;
        T)
            # Replay seed 68, v2. The CUP sequence spans the detach barrier.
            printf '\033[2J\033[HBEGIN\033[7;2'
            touch split
            for ((j=0; j<1200; j++)); do
                [[ -e resume-split ]] && break
                sleep .025
            done
            [[ -e resume-split ]] || exit 2
            printf 'HJOIN\033[8;1HEND68'
            touch split-done
            ;;
        S)
            if [[ -f history-batch ]]; then
                # The footprint driver detaches before releasing this batch.
                stty -onlcr
                touch history-armed
                for ((j=0; j<1200; j++)); do
                    [[ -f history-go ]] && break
                    sleep .025
                done
                [[ -f history-go ]] || exit 2
                cat history-batch
                touch history-done
                continue
            fi
            # One 8 KiB burst per harness request.
            printf -v row '%0119d' 0
            for ((j=0; j<68; j++)); do printf '%s\r' "$row"; done
            printf '\033[2J\033[HBURST-END'
            ;;
        D)
            if [[ -e measure ]]; then
                touch armed
                for ((j=0; j<400; j++)); do
                    [[ -e measure ]] || break
                    sleep 0.025
                done
                [[ ! -e measure ]] || exit 2
            fi
            printf '\r\nPID %s SIZE %s END' "$$" "$(stty size)" ;;
        a|b) printf '<%s>' "$key" ;;
        Q) exit 0 ;;
    esac
done
