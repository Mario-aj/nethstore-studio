#!/usr/bin/env bash
# Corre no fim do make up (só no modo lan): confere o certificado que o Caddy
# serve e reinicia o Caddy se ele já tiver vencido.
#
# Se a stack ficar parada mais de 7 dias, o intermediário da CA interna vence.
# Ao arrancar, o Caddy emite o certificado do site com o intermediário velho
# (o certificado nasce vencido) e só depois renova o intermediário. A correção
# só chega na verificação seguinte, 10 min depois, e até lá a app mostra
# "Desligado". Reiniciar o Caddy, já com o intermediário novo, resolve.
set -euo pipefail
cd "$(dirname "$0")/.."
COMPOSE=${COMPOSE:-docker compose --project-directory . -f deploy/docker-compose.yml}
WAIT_SECONDS=${CERT_WAIT_SECONDS:-60}

env_value() { grep -E "^$1=" .env | tail -n 1 | cut -d= -f2- || true; }

[[ $(env_value DEPLOY_MODE) == lan ]] || exit 0
host=$(env_value LAN_HOST)

# Porta publicada pelo Caddy (respeita BIND_ADDR); 0.0.0.0 vira 127.0.0.1.
addr=${CERT_CHECK_ADDR:-$($COMPOSE port caddy 443 | head -n 1)}
addr=${addr/#0.0.0.0:/127.0.0.1:}
addr=${addr/#\[::\]:/[::1]:}

# Certificado do site servido para $host, em PEM. Vazio se não veio nenhum.
served_cert() {
	openssl s_client -connect "$addr" -servername "$host" </dev/null 2>/dev/null |
		openssl x509 2>/dev/null || true
}

# 0: válido. 1: vencido. 2: o Caddy não devolveu certificado.
cert_state() {
	local pem
	pem=$(served_cert)
	[[ -n $pem ]] || return 2
	openssl x509 -noout -checkend 0 <<<"$pem" >/dev/null || return 1
}

not_after() { served_cert | openssl x509 -noout -enddate 2>/dev/null | cut -d= -f2-; }

state=0
cert_state || state=$?
case $state in
0)
	echo "Certificado de $host válido até $(not_after)."
	exit 0
	;;
2)
	echo "Aviso: o Caddy não devolveu certificado para $host em $addr." >&2
	exit 0
	;;
esac

echo "O certificado de $host servido pelo Caddy venceu em $(not_after). A reiniciar o Caddy..."
$COMPOSE restart caddy >/dev/null
deadline=$((SECONDS + WAIT_SECONDS))
until cert_state; do
	if ((SECONDS >= deadline)); then
		echo "O Caddy continua sem um certificado válido para $host. Veja: $COMPOSE logs caddy" >&2
		exit 1
	fi
	sleep 1
done
echo "Certificado de $host renovado, válido até $(not_after)."
