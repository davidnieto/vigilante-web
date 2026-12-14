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
#   SLOW_SECONDS         segundos a partir de los que una página cuenta como lenta (5)
#   BASE_URL, STATE_FILE, REMIND_EVERY, RETRIES, RETRY_WAIT  para pruebas

set -u

BASE_URL="${BASE_URL:-https://comunidad.tutellus.com}"
STATE_FILE="${STATE_FILE:-state/state.env}"
REMIND_EVERY="${REMIND_EVERY:-3600}"
RETRIES="${RETRIES:-3}"
RETRY_WAIT="${RETRY_WAIT:-15}"
TIMEOUT=30
SLOW_SECONDS="${SLOW_SECONDS:-5}"
USER_AGENT="comunidad-vigilante/1.0"

# nombre | ruta | código esperado | texto que debe aparecer (expresión regular,
# se busca en cabeceras y cuerpo)
CHECKS=(
  'Portada (debe mandar al inicio de sesión)|/|302|location:.*iniciar-sesion'
  'Página de inicio de sesión|/iniciar-sesion/|200|name="pwd"'
  'Registro de alumno|/registro-alumno/|200|Registro Alumno'
  'WordPress y base de datos|/wp-json/|200|"name":"Comunidad Tutellus"'
  'LearnDash (cursos)|/wp-json/|200|ldlms\\/v2'
  'BuddyBoss (comunidad)|/wp-json/|200|buddyboss\\/v1'
)

tmp="$(mktemp)"
trap 'rm -f "$tmp" "$tmp.time"' EXIT

# Devuelve vacío si la comprobación pasa, o el motivo del fallo.
check_once() {
  local path="$1" want_code="$2" pattern="$3" code out
  out="$(curl -s -i -m "$TIMEOUT" -A "$USER_AGENT" -o "$tmp" -w '%{http_code} %{time_total}' "$BASE_URL$path" 2>/dev/null)"
  code="${out%% *}"
  echo "${out##* }" >"$tmp.time"
  if [ "$code" = "000" ] || [ -z "$code" ]; then
    echo "no responde (sin conexión o más de ${TIMEOUT}s)"
  elif [ "$code" != "$want_code" ]; then
    echo "responde $code (se esperaba $want_code)"
  elif ! grep -qiE -- "$pattern" "$tmp"; then
    echo "responde $code pero falta el contenido esperado"
  fi
}

# ¿Tarda $1 segundos más que el umbral?
is_slow() { awk -v t="$1" -v max="$SLOW_SECONDS" 'BEGIN { exit !(t >= max) }'; }

failures=()
slow=()
for check in "${CHECKS[@]}"; do
  IFS='|' read -r name path want_code pattern <<<"$check"
  reason=""
  for attempt in $(seq 1 "$RETRIES"); do
    reason="$(check_once "$path" "$want_code" "$pattern")"
    [ -z "$reason" ] && break
    [ "$attempt" -lt "$RETRIES" ] && sleep "$RETRY_WAIT"
  done
  if [ -z "$reason" ]; then
    secs="$(cat "$tmp.time" 2>/dev/null || echo 0)"
    if is_slow "$secs"; then
      # Se mide otra vez para no avisar por un tirón puntual.
      sleep "$RETRY_WAIT"
      [ -z "$(check_once "$path" "$want_code" "$pattern")" ] && secs="$(cat "$tmp.time")"
    fi
    if is_slow "$secs"; then
      echo "LENTA  $name: ${secs}s"
      slow+=("• **$name**: tarda $(printf '%.0f' "$secs") s")
    else
      echo "OK     $name (${secs}s)"
    fi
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
elif [ "${#slow[@]}" -gt 0 ]; then
  list="$(printf '%s\n' "${slow[@]}")"
  if [ "$status" != "slow" ]; then
    notify "🟡 **comunidad.tutellus.com responde, pero lenta** (lo normal es 1 s)
$list" || rc=1
    status="slow"; down_since="$now"; last_notified="$now"
  elif [ $((now - last_notified)) -ge "$REMIND_EVERY" ]; then
    notify "🟡 **comunidad.tutellus.com sigue lenta** (desde hace $(human $((now - down_since))))
$list" || rc=1
    last_notified="$now"
  fi
elif [ "$status" = "slow" ]; then
  notify "🟢 **comunidad.tutellus.com vuelve a responder rápido** (estuvo lenta $(human $((now - down_since))))" || rc=1
  status="up"; down_since=0; last_notified=0
fi

mkdir -p "$(dirname "$STATE_FILE")"
printf 'status=%s\ndown_since=%s\nlast_notified=%s\n' "$status" "$down_since" "$last_notified" >"$STATE_FILE"

changed=false
[ "$before" != "$status|$down_since|$last_notified" ] && changed=true
[ -n "${GITHUB_OUTPUT:-}" ] && echo "changed=$changed" >>"$GITHUB_OUTPUT"
echo "Estado: $status (cambió: $changed)"
exit "$rc"
