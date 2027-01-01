#!/bin/sh
# Interactive OSC 7501 (Program Status Protocol) demo helper for Prorab.
# Spec: https://mitchellh.com/writing/program-status-osc7501

set -eu

osc7501() {
    printf '\033]7501;%s\033\\' "$1"
}

osc94() {
    if [ $# -ge 2 ]; then
        printf '\033]9;4;%s;%s\033\\' "$1" "$2"
    else
        printf '\033]9;4;%s\033\\' "$1"
    fi
}

b64() {
    printf '%s' "$1" | base64 | tr -d '\n'
}

mode="${1:-permission}"

case "$mode" in
    permission)
        echo "Starting terraform plan..."
        osc7501 "state=working:progress=30:app=terraform:msg=$(b64 'Planning infrastructure changes')"
        sleep 1
        osc7501 "state=working:progress=70:app=terraform:msg=$(b64 '3 to add, 0 to destroy')"
        sleep 1
        echo ""
        echo "Plan: 3 to add, 0 to change, 0 to destroy."
        printf "Apply these changes? [y/N] "
        osc7501 "state=blocked:kind=permission:app=terraform:msg=$(b64 'Apply 3 changes?')"
        if read -r answer; then
            echo ""
            if [ "$answer" = "y" ] || [ "$answer" = "Y" ]; then
                osc7501 "state=working:progress=90:app=terraform:msg=$(b64 'Applying changes...')"
                echo "Applying..."
                sleep 1
                osc7501 "state=done:app=terraform:msg=$(b64 'Applied 3 resources')"
                echo "Done! Applied 3 resources. (Press Restart to run again.)"
            else
                osc7501 "state=clear"
                echo "Cancelled."
            fi
        fi
        exec tail -f /dev/null
        ;;

    auth)
        echo "Connecting to remote registry..."
        osc7501 "state=working:app=gh:msg=$(b64 'Checking session')"
        sleep 1
        echo "Session expired."
        printf "Paste token (or press Enter to simulate login): "
        osc7501 "state=blocked:kind=auth:app=gh:msg=$(b64 'Re-authenticate required')"
        if read -r _; then
            echo ""
            osc7501 "state=done:app=gh:msg=$(b64 'Authenticated')"
            echo "Authenticated!"
        fi
        exec tail -f /dev/null
        ;;

    error)
        echo "Running database migration..."
        osc7501 "state=working:progress=40:app=migrate:title=$(b64 'Production'):msg=$(b64 'Running 20261223_add_email.sql')"
        sleep 2
        echo "ERROR: column \"email\" already exists"
        osc7501 "state=error:app=migrate:title=$(b64 'Production'):msg=$(b64 'Migration failed: column email already exists')"
        echo "(Status stays ERROR so you can test Cmd+E and Copy Last Error / Cmd+Shift+C.)"
        exec tail -f /dev/null
        ;;

    progress)
        while true; do
            for pct in 10 35 65 90 100; do
                echo "Building bundle... ${pct}%"
                osc7501 "state=working:progress=${pct}:app=build:msg=$(b64 "Compiling assets (${pct}%)")"
                sleep 2
            done
            echo "Build complete."
            osc7501 "state=done:app=build:msg=$(b64 'Bundle ready')"
            sleep 5
        done
        ;;

    osc94)
        while true; do
            echo "Preparing task (OSC 9;4 indeterminate)..."
            osc94 3
            sleep 2

            for pct in 15 45 75 100; do
                echo "Downloading artifacts... ${pct}% (OSC 9;4;1;${pct})"
                osc94 1 "$pct"
                sleep 2
            done

            echo "Paused at 60% (OSC 9;4;4;60)..."
            osc94 4 60
            sleep 2

            echo "Error at 80% (OSC 9;4;2;80)..."
            osc94 2 80
            sleep 2

            echo "Cleared (OSC 9;4;0)."
            osc94 0
            sleep 3
        done
        ;;

    query)
        echo "Querying terminal for OSC 7501 capability support (ESC ] 7501 ; ? ST)..."
        # Put terminal in raw no-echo mode briefly to read the reply from libghostty-vt
        old_stty=$(stty -g 2>/dev/null || true)
        if [ -n "$old_stty" ]; then
            stty raw -echo min 0 time 10
        fi
        printf '\033]7501;?\033\\'
        reply=$(dd bs=256 count=1 2>/dev/null || true)
        if [ -n "$old_stty" ]; then
            stty "$old_stty"
        fi
        printable=$(printf '%s' "$reply" | LC_ALL=C tr '\033' '^')
        echo "Terminal replied: ${printable:-<no reply>}"
        exec tail -f /dev/null
        ;;

    *)
        echo "Unknown mode: $mode" >&2
        exit 1
        ;;
esac
