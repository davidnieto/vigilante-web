#!/usr/bin/env bash
# Vigilante de comunidad.tutellus.com.
# Comprueba las páginas clave y avisa en Discord cuando la web cae, mientras
# sigue caída (un recordatorio por hora) y cuando se recupera.
#
# Variables:
#   DISCORD_WEBHOOK_URL  dirección del webhook (obligatoria salvo con DRY_RUN=1)
#   DISCORD_MENTION      opcional, p. ej. "<@123456789>" para que suene la mención
#   DRY_RUN=1            imprime el aviso en vez de enviarlo
#   NOTE_PREFIX          texto que se antepone al aviso (para pruebas)
#   BASE_URL, STATE_FILE, REMIND_EVERY, RETRIES, RETRY_WAIT  para pruebas

set -u

BASE_URL="${BASE_URL:-https://comunidad.tutellus.com}"
STATE_FILE="${STATE_FILE:-state/state.env}"
REMIND_EVERY="${REMIND_EVERY:-3600}"
RETRIES="${RETRIES:-3}"
RETRY_WAIT="${RETRY_WAIT:-15}"
TIMEOUT=30
USER_AGENT="comunidad-vigilante/1.0"

# nombre | ruta | código esperado | texto que debe aparecer (expresión regular,
# se busca en cabeceras y cuerpo)
CHECKS=(
  'Portada (debe mandar al inicio de sesión)|/|302|location:.*iniciar-sesion'
  'Página de inicio de sesión|/iniciar-sesion/|200|name="pwd"'
  'Registro de alumno|/registro-alumno/|200|Registro Alumno'
  'WordPress y base de datos|/wp-json/|200|"name":"Comunidad Tutellus"'
  'Webhook de ActiveCampaign|/wp-json/|200|activecampaign\\/webhooks'
  'LearnDash (cursos)|/wp-json/|200|ldlms\\/v2'
  'BuddyBoss (comunidad)|/wp-json/|200|buddyboss\\/v1'
)

tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT

# Devuelve vacío si la comprobación pasa, o el motivo del fallo.
check_once() {
  local path="$1" want_code="$2" pattern="$3" code
  code="$(curl -s -i -m "$TIMEOUT" -A "$USER_AGENT" -o "$tmp" -w '%{http_code}' "$BASE_URL$path" 2>/dev/null)"
  if [ "$code" = "000" ] || [ -z "$code" ]; then
    echo "no responde (sin conexión o más de ${TIMEOUT}s)"
  elif [ "$code" != "$want_code" ]; then
    echo "responde $code (se esperaba $want_code)"
  elif ! grep -qiE -- "$pattern" "$tmp"; then
    echo "responde $code pero falta el contenido esperado"
  fi
}

failures=()
for check in "${CHECKS[@]}"; do
  IFS='|' read -r name path want_code pattern <<<"$check"
  reason=""
  for attempt in $(seq 1 "$RETRIES"); do
    reason="$(check_once "$path" "$want_code" "$pattern")"
    [ -z "$reason" ] && break
    [ "$attempt" -lt "$RETRIES" ] && sleep "$RETRY_WAIT"
  done
  if [ -z "$reason" ]; then
    echo "OK     $name"
  else
    echo "FALLO  $name: $reason"
    failures+=("• **$name**: $reason")
  fi
done

# Estado anterior
status="up"; down_since=0; last_notified=0
# shellcheck disable=SC1090
[ -f "$STATE_FILE" ] && . "$STATE_FILE"
before="$status|$down_since|$last_notified"
now="$(date +%s)"

human() { # segundos -> "1 h 05 min"
  local s="$1"
  if [ "$s" -ge 3600 ]; then printf '%d h %02d min' $((s / 3600)) $((s % 3600 / 60))
  else printf '%d min' $((s / 60)); fi
}

notify() {
  local text="$1"
  text="${NOTE_PREFIX:-}$text"
  [ -n "${DISCORD_MENTION:-}" ] && text="$DISCORD_MENTION $text"
  if [ "${DRY_RUN:-0}" = "1" ]; then
    printf -- '--- aviso (no enviado) ---\n%s\n---\n' "$text"
    return 0
  fi
  if [ -z "${DISCORD_WEBHOOK_URL:-}" ]; then
    echo "Falta DISCORD_WEBHOOK_URL" >&2
    return 1
  fi
  local payload code
  payload="$(jq -n --arg content "$text" '{content: $content}')"
  code="$(curl -s -o /dev/null -w '%{http_code}' -m 20 -H 'Content-Type: application/json' -d "$payload" "$DISCORD_WEBHOOK_URL")"
  if [ "$code" != "204" ] && [ "$code" != "200" ]; then
    echo "Discord respondió $code" >&2
    return 1
  fi
}

rc=0
if [ "${#failures[@]}" -gt 0 ]; then
  list="$(printf '%s\n' "${failures[@]}")"
  if [ "$status" != "down" ]; then
    notify "🔴 **comunidad.tutellus.com tiene problemas**
$list" || rc=1
    status="down"; down_since="$now"; last_notified="$now"
  elif [ $((now - last_notified)) -ge "$REMIND_EVERY" ]; then
    notify "🔴 **comunidad.tutellus.com sigue con problemas** (desde hace $(human $((now - down_since))))
$list" || rc=1
    last_notified="$now"
  fi
elif [ "$status" = "down" ]; then
  notify "🟢 **comunidad.tutellus.com vuelve a funcionar** (estuvo con problemas $(human $((now - down_since))))" || rc=1
  status="up"; down_since=0; last_notified=0
fi

mkdir -p "$(dirname "$STATE_FILE")"
printf 'status=%s\ndown_since=%s\nlast_notified=%s\n' "$status" "$down_since" "$last_notified" >"$STATE_FILE"

changed=false
[ "$before" != "$status|$down_since|$last_notified" ] && changed=true
[ -n "${GITHUB_OUTPUT:-}" ] && echo "changed=$changed" >>"$GITHUB_OUTPUT"
echo "Estado: $status (cambió: $changed)"
exit "$rc"
