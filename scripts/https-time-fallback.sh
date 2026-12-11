#!/usr/bin/env bash
set -euo pipefail

# NTP(UDP 123)가 막힌 네트워크용 시계 보정 (root, systemd timer).
# Pi는 RTC가 없어 부팅 시 fake-hwclock(마지막 저장 시각)로 시작한다 → 며칠 꺼져 있었으면
# 그만큼 늦다. 시계가 크게 틀리면 Firestore 서비스계정 JWT가 거부되고(UNAUTHENTICATED)
# TLS 인증서 유효기간 검사도 실패해 인화가 멈춘다. NTP가 안 맞춰졌을 때만 HTTPS 응답의
# Date 헤더로 맞춘다 — 443은 Firestore용으로 어차피 열려 있어야 한다.

URL="${TIME_FALLBACK_URL:-https://www.google.com}"
MIN_DRIFT_SEC="${TIME_FALLBACK_MIN_DRIFT_SEC:-60}"

log() { printf '[time-fallback] %s\n' "$*"; }

[ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null || echo no)" = "yes" ] && exit 0

fetch_date() {
  curl "$@" -sSI --max-time 10 "$URL" 2>/dev/null | tr -d '\r' | sed -n 's/^[Dd]ate: //p' | head -1
}

# 시계가 많이 늦으면 인증서가 "아직 유효하지 않음"으로 보여 검증이 실패한다 → 그때만 -k.
insecure=0
hdr="$(fetch_date || true)"
if [ -z "$hdr" ]; then
  hdr="$(fetch_date -k || true)"
  insecure=1
fi
if [ -z "$hdr" ]; then
  log "no Date header from $URL (offline?)"
  exit 0
fi

remote="$(date -u -d "$hdr" +%s 2>/dev/null || true)"
if [ -z "$remote" ]; then
  log "unparsable Date header: $hdr"
  exit 0
fi

before="$(date -u +%s)"
drift=$((remote - before))
# fake-hwclock은 항상 '과거'에서 시작하므로 앞으로만 당긴다(뒤로 돌리면 타이머·쿨다운이 꼬인다).
[ "$drift" -ge "$MIN_DRIFT_SEC" ] || exit 0

date -u -s "@${remote}" >/dev/null

# -k로 얻은 시각은 위조됐을 수 있다(MITM·캡티브 포털). 새 시각에서 인증서 검증이 통과해야만
# 채택한다 — 가짜 서버는 유효한 인증서를 못 내므로 먼 미래로 밀어 Firestore를 영구히 막지 못한다.
if [ "$insecure" = 1 ] && [ -z "$(fetch_date || true)" ]; then
  date -u -s "@$((before + SECONDS))" >/dev/null
  log "rejected unverified Date from $URL (TLS still fails at that time); clock restored"
  exit 0
fi

log "NTP not synchronized; clock moved forward ${drift}s from HTTPS Date ($URL)"
command -v fake-hwclock >/dev/null 2>&1 && fake-hwclock save >/dev/null 2>&1 || true
