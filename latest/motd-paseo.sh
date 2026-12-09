#!/bin/bash
# /etc/mesa/motd-paseo.sh — MESA Paseo panel appended to the MESA landing
# screen (/etc/motd runs the base image's splash first, then this). Shown in
# every Paseo terminal, so it stays short and does no slow work.
R=$'\e[0m'
C=$'\e[38;2;45;212;191m'; T=$'\e[38;2;205;217;229m'
M=$'\e[38;2;74;98;114m'; G=$'\e[38;2;74;222;128m'; O=$'\e[38;2;212;113;42m'

printf '  %sPASEO%s  %s%s%s  %s· agents, terminals and schedules in this browser tab%s\n' \
    "$C" "$R" "$T" "${MESA_PASEO_VERSION:-$(cat /etc/mesa/paseo/version 2>/dev/null)}" "$R" "$M" "$R"
if [ -s "$HOME/.config/aiverde/env" ]; then
    printf '  %sAI VERDE%s key saved  %s· providers: OpenCode (aiverde/...), Goose · change it: %saiverde-setup%s\n' "$C" "$T" "$M" "$G" "$R"
else
    printf '  %sAI VERDE%s models:  %saiverde-setup%s  %s(paste your key from https://chat.cyverse.ai once per session)%s\n' "$C" "$R" "$G" "$R" "$M" "$R"
fi
printf '  %sKeep results in%s /data-store/iplant/home/%s  %s· the home directory is discarded at the end%s\n' \
    "$C" "$T" "${IPLANT_USER:-<you>}" "$M" "$R"
printf '  %sClone repos to%s ~/work %sor%s ~/data-store/<name>  %s· not under ~/data-store/home (network mount)%s\n' \
    "$C" "$T" "$M" "$T" "$M" "$R"
if [ ! -e /etc/mesa/sandbox ]; then
    printf '  %sThis image has passwordless sudo, and so do the agents you start here.%s\n' "$O" "$R"
    printf '  %sFor unattended or bypass-mode agents use the "MESA Paseo Sandbox" app.%s\n' "$O" "$R"
fi
printf '  %sRestart Paseo:%s paseo daemon restart  %s· pairing a phone bypasses CyVerse sign-in: read the README first%s\n\n' \
    "$C" "$T" "$M" "$R"
