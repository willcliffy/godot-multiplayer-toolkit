#!/usr/bin/env bash
set -euo pipefail

domain=$1
app_name=$2
dedicated=$3
turn=$4
dedicated_port=$5
release=$(basename "$PWD")

if [[ ! $domain =~ ^[a-zA-Z0-9][a-zA-Z0-9.-]+$ ||
      ! $app_name =~ ^[a-z][a-z0-9-]{1,31}$ ||
      ! $dedicated =~ ^(yes|no)$ || ! $turn =~ ^(yes|no)$ ||
      ! $dedicated_port =~ ^[0-9]{1,5}$ ||
      ! $release =~ ^gmt-deploy-[a-f0-9]{24}$ ]]; then
    echo "Invalid deployment arguments" >&2
    exit 1
fi

test -s web/index.html
if [[ $dedicated == yes ]]; then
    test -s linux/gameserver.x86_64
    test -s gmt-dedicated-server.service
fi
if [[ $turn == yes ]]; then
    test -s gmt-signaling
    test -s gmt-signaling.service
fi

# Serialize provisioning and publishing across concurrent deploys.
exec 9>"/run/lock/${app_name}-deploy.lock"
flock 9
export DEBIAN_FRONTEND=noninteractive

if command -v cloud-init >/dev/null 2>&1; then
    cloud-init status --wait || true
fi

package_installed() {
    [[ $(dpkg-query -W -f='${Status}' "$1" 2>/dev/null || true) == 'install ok installed' ]]
}

# Ubuntu 22.04/24.04: install Caddy from the official stable repository for auto-HTTPS.
if ! package_installed caddy; then
    apt-get update
    apt-get install -y ca-certificates curl gnupg
    caddy_repo=https://dl.cloudsmith.io/public/caddy/stable
    curl -fsSL --retry 3 "$caddy_repo/gpg.key" | gpg --batch --dearmor > caddy-stable.gpg
    curl -fsSL --retry 3 "$caddy_repo/debian.deb.txt" -o caddy-stable.list
    install -m 0644 caddy-stable.gpg /usr/share/keyrings/caddy-stable-archive-keyring.gpg
    install -m 0644 caddy-stable.list /etc/apt/sources.list.d/caddy-stable.list
    apt-get update
    apt-get install -y caddy
fi

if ! package_installed ufw; then
    apt-get update
    apt-get install -y ufw
fi

ufw allow 22/tcp
ufw allow 80/tcp
ufw allow 443/tcp
if [[ $dedicated == yes ]]; then
    ufw allow "${dedicated_port}/tcp"
    ufw allow "${dedicated_port}/udp"
fi
ufw --force enable

configure_signaling() {
    local directory="/opt/${app_name}/signaling"
    local unit_name="${app_name}-signaling.service"
    install -d -m 0755 "$directory"
    install -m 0755 gmt-signaling "$directory/gmt-signaling.new"
    mv -f -- "$directory/gmt-signaling.new" "$directory/gmt-signaling"

    sed -e "s|<APP_NAME>|${app_name}|g" gmt-signaling.service > "/etc/systemd/system/${unit_name}"
    chmod 0644 "/etc/systemd/system/${unit_name}"
    systemctl daemon-reload
    systemctl enable --now "$unit_name"
    systemctl restart "$unit_name"
    systemctl is-active --quiet "$unit_name"
}

configure_turn() {
    local public_ip
    public_ip=$(ip -4 route get 1.1.1.1 | awk '{ for (i=1; i<NF; i++) if ($i=="src") { print $(i+1); exit } }')
    if [[ ! $public_ip =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
        echo "Could not determine this host's public IPv4 address for coturn" >&2
        return 1
    fi

    local etc_dir="/etc/${app_name}"
    install -d -m 0700 "$etc_dir"
    (
        umask 077
        for name in turn-secret invite-token; do
            if [[ ! -s "$etc_dir/$name" ]]; then
                openssl rand -hex 32 > "$etc_dir/$name.new"
                mv "$etc_dir/$name.new" "$etc_dir/$name"
            fi
        done
        printf 'GMT_TURN_URL=turn:%s:3478\n' "$domain" > "$etc_dir/signaling.env"
        cat > "$etc_dir/turnserver.conf.new" <<EOF
listening-ip=$public_ip
relay-ip=$public_ip
listening-port=3478
min-port=49160
max-port=49200
realm=$domain
fingerprint
use-auth-secret
static-auth-secret=$(cat "$etc_dir/turn-secret")
user-quota=12
total-quota=24
no-cli
no-tls
no-dtls
no-multicast-peers
denied-peer-ip=0.0.0.0-0.255.255.255
denied-peer-ip=10.0.0.0-10.255.255.255
denied-peer-ip=100.64.0.0-100.127.255.255
denied-peer-ip=127.0.0.0-127.255.255.255
denied-peer-ip=169.254.0.0-169.254.255.255
denied-peer-ip=172.16.0.0-172.31.255.255
denied-peer-ip=192.168.0.0-192.168.255.255
EOF
    )
    if [[ ! -f /etc/turnserver.conf ]] || ! cmp -s "$etc_dir/turnserver.conf.new" /etc/turnserver.conf; then
        install -o root -g turnserver -m 0640 "$etc_dir/turnserver.conf.new" /etc/turnserver.conf
        systemctl restart coturn || true
    fi
    rm -f "$etc_dir/turnserver.conf.new"
    systemctl enable --now coturn
    systemctl is-active --quiet coturn
}

if [[ $turn == yes ]]; then
    if ! package_installed coturn; then
        apt-get update
        apt-get install -y coturn
    fi
    configure_turn
    configure_signaling
    ufw allow 3478/tcp
    ufw allow 3478/udp
    ufw allow 49160:49200/udp
fi

if [[ $dedicated == yes ]]; then
    local_server_dir="/opt/${app_name}/server"
    server_unit="${app_name}-server.service"
    install -d "$local_server_dir"
    sed -e "s|<APP_NAME>|${app_name}|g" -e "s|<PORT>|${dedicated_port}|g" \
        gmt-dedicated-server.service > "/etc/systemd/system/${server_unit}"
    chmod 0644 "/etc/systemd/system/${server_unit}"
    if ! id -u gameserver >/dev/null 2>&1; then
        useradd --system --user-group --home-dir "$local_server_dir" gameserver
    fi
    systemctl daemon-reload
    systemctl stop "$server_unit" || true
    cp -a linux/. "$local_server_dir/"
    chmod 0755 "$local_server_dir/gameserver.x86_64"
    systemctl enable --now "$server_unit"
    systemctl is-active --quiet "$server_unit"
fi

{
    printf '%s {\n' "$domain"
    printf '    root * /var/www/%s/current\n' "$app_name"
    cat <<'EOF'
    header {
        Cross-Origin-Opener-Policy same-origin
        Cross-Origin-Embedder-Policy require-corp
    }
    route {
EOF
    if [[ $turn == yes ]]; then
        printf '        reverse_proxy /signal 127.0.0.1:8080\n'
    fi
    if [[ $dedicated == yes ]]; then
        printf '        @ws_path path /ws\n'
        printf '        reverse_proxy @ws_path 127.0.0.1:%s\n' "$dedicated_port"
        printf '        @ws_upgrade header Upgrade websocket\n'
        printf '        reverse_proxy @ws_upgrade 127.0.0.1:%s\n' "$dedicated_port"
    fi
    printf '        file_server\n    }\n}\n'
} > Caddyfile

caddy validate --config "$PWD/Caddyfile" --adapter caddyfile
if [[ ! -f /etc/caddy/Caddyfile ]] || ! cmp -s Caddyfile /etc/caddy/Caddyfile; then
    install -m 0644 Caddyfile /etc/caddy/Caddyfile
fi
systemctl enable --now caddy
systemctl reload caddy

web_root="/var/www/${app_name}"
install -d -m 0755 "$web_root"
cp -a web "$web_root/$release"
chmod -R a+rX "$web_root/$release"
previous=$(readlink "$web_root/current" || true)
ln -s "$release" "$web_root/$release-link"
mv -Tf "$web_root/$release-link" "$web_root/current"
if [[ $previous =~ ^gmt-deploy-[a-f0-9]{24}$ && $previous != "$release" ]]; then
    rm -rf -- "$web_root/$previous"
fi
