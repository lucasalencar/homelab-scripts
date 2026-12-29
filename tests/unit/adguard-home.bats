#!/usr/bin/env bats

setup() {
  export MOCK_TMPDIR=$(mktemp -d)
  export MOCK_LOG="$MOCK_TMPDIR/mock.log"
  export PATH="$BATS_TEST_DIRNAME/../helpers/mocks:$PATH"
  export REPO_ROOT="$BATS_TEST_DIRNAME/../.."
  export BASH_ENV="$BATS_TEST_DIRNAME/../helpers/bypass_root.sh"
  export ADGUARD_COOKIE_FILE="$MOCK_TMPDIR/adguard_cookies.txt"
  export MOCK_PCT_LIST=$'VMID       Status     Lock         Name\n103        running                 adguard\n104        running                 caddy'
  export MOCK_PCT_CONFIG="hostname: adguard
net0: name=eth0,bridge=vmbr0,hwaddr=BC:24:11:A7:E4:E5,ip=dhcp"
  export MOCK_PCT_STATUS="status: running"
  export MOCK_PCT_EXEC_HOSTNAME_I="192.168.31.22"
}

teardown() {
  rm -rf "$MOCK_TMPDIR"
}

# -------------------------------------------------------------------
# adguard-home/install.sh
# -------------------------------------------------------------------

@test "adguard install pins its own static IP" {
  export MOCK_PCT_LIST=$'VMID       Status     Lock         Name\n103        running                 adguard'

  # configure.sh needs the Caddy container, so a full mocked install fails
  # after the pin; assert the pin, which runs before configuration.
  run bash "$REPO_ROOT/adguard-home/install.sh" 2>&1
  /usr/bin/grep -q "^pct set 103 -net0 .*ip=192.168.31.22/24,gw=192.168.31.1" "$MOCK_LOG"
}

@test "adguard install honors ADGUARD_STATIC_IP override" {
  export MOCK_PCT_LIST=$'VMID       Status     Lock         Name\n103        running                 adguard'
  export ADGUARD_STATIC_IP="192.168.31.23/24"

  run bash "$REPO_ROOT/adguard-home/install.sh" 2>&1
  /usr/bin/grep -q "^pct set 103 -net0 .*ip=192.168.31.23/24,gw=192.168.31.1" "$MOCK_LOG"
}

@test "adguard install configures the full AdGuard setup once" {
  export MOCK_ADGUARD_DNS_INFO='{"upstream_dns":["1.1.1.1"],"upstream_dns_file":""}'
  export MOCK_ADGUARD_REWRITES='[]'
  export MOCK_ADGUARD_QUERYLOG_CONFIG='{"enabled":true,"interval":2592000000,"anonymize_client_ip":false,"ignored":[],"ignored_enabled":false}'
  export MOCK_ADGUARD_FILTERING_STATUS='{"enabled":true,"interval":24,"filters":[],"whitelist_filters":[],"user_rules":[]}'

  run bash -c "printf 'admin\ns3cret-adguard\n' | bash \"$REPO_ROOT/adguard-home/install.sh\" 2>&1"
  [ "$status" -eq 0 ]
  /usr/bin/grep -q "/control/dns_config" "$MOCK_LOG"
  /usr/bin/grep -q "https://security.cloudflare-dns.com/dns-query" "$MOCK_LOG"
  /usr/bin/grep -q "/control/rewrite/add" "$MOCK_LOG"
  /usr/bin/grep -q -F '*.marx.home' "$MOCK_LOG"
  /usr/bin/grep -q -F 'adguard.marx.home' "$MOCK_LOG"
  /usr/bin/grep -q "/control/querylog/config/update" "$MOCK_LOG"
  /usr/bin/grep -q '"interval": 604800000' "$MOCK_LOG"
  [ "$(/usr/bin/grep -c "/control/filtering/add_url" "$MOCK_LOG")" -eq 2 ]
  /usr/bin/grep -q "filter_1.txt" "$MOCK_LOG"
  /usr/bin/grep -q "filter_2.txt" "$MOCK_LOG"
  [[ "$output" == *"AdGuard Home configuration complete!"* ]]
  [[ "$output" != *"s3cret-adguard"* ]]
  ! /usr/bin/grep -q "s3cret-adguard" "$MOCK_LOG"
}

# -------------------------------------------------------------------
# adguard-home/configure.sh
# -------------------------------------------------------------------

@test "configure help lists sections and unknown sections fail before touching Proxmox" {
  run bash "$REPO_ROOT/adguard-home/configure.sh" --help 2>&1
  [ "$status" -eq 0 ]
  [[ "$output" == *"upstream"* ]]
  [[ "$output" == *"rewrites"* ]]
  [[ "$output" == *"retention"* ]]
  [[ "$output" == *"filters"* ]]

  run bash "$REPO_ROOT/adguard-home/configure.sh" bogus 2>&1
  [ "$status" -ne 0 ]
  [[ "$output" == *"Unknown section: bogus"* ]]
  [ ! -s "$MOCK_LOG" ]
}

@test "configure filters runs without Caddy and skips other sections" {
  export MOCK_PCT_LIST=$'VMID       Status     Lock         Name\n103        running                 adguard'
  export MOCK_ADGUARD_FILTERING_STATUS='{"enabled":true,"interval":24,"filters":[],"whitelist_filters":[],"user_rules":[]}'

  run bash -c "printf 'admin\ns3cret-adguard\n' | bash \"$REPO_ROOT/adguard-home/configure.sh\" filters 2>&1"
  [ "$status" -eq 0 ]
  [ "$(/usr/bin/grep -c "/control/filtering/add_url" "$MOCK_LOG")" -eq 2 ]
  for endpoint in dns_info dns_config rewrite querylog; do
    run /usr/bin/grep -q "/control/${endpoint}" "$MOCK_LOG"
    [ "$status" -ne 0 ]
  done
}

@test "configure runs multiple selected sections without Caddy" {
  export MOCK_PCT_LIST=$'VMID       Status     Lock         Name\n103        running                 adguard'
  export MOCK_ADGUARD_DNS_INFO='{"upstream_dns":["1.1.1.1"],"upstream_dns_file":""}'
  export MOCK_ADGUARD_QUERYLOG_CONFIG='{"enabled":true,"interval":2592000000,"anonymize_client_ip":false,"ignored":[],"ignored_enabled":false}'

  run bash -c "printf 'admin\ns3cret-adguard\n' | bash \"$REPO_ROOT/adguard-home/configure.sh\" upstream retention 2>&1"
  [ "$status" -eq 0 ]
  /usr/bin/grep -q "/control/dns_config" "$MOCK_LOG"
  /usr/bin/grep -q "/control/querylog/config/update" "$MOCK_LOG"
  for endpoint in rewrite filtering; do
    run /usr/bin/grep -q "/control/${endpoint}" "$MOCK_LOG"
    [ "$status" -ne 0 ]
  done
}

@test "configure rewrites runs alone and does not touch other settings" {
  export MOCK_ADGUARD_REWRITE_SETTINGS='{"enabled":true}'
  export MOCK_ADGUARD_REWRITES='[{"domain":"*.marx.home","answer":"192.168.31.22","enabled":true},{"domain":"adguard.marx.home","answer":"192.168.31.22","enabled":true}]'

  run bash -c "printf 'admin\ns3cret-adguard\n' | bash \"$REPO_ROOT/adguard-home/configure.sh\" rewrites 2>&1"
  [ "$status" -eq 0 ]
  /usr/bin/grep -q "/control/rewrite/list" "$MOCK_LOG"
  for endpoint in dns_info dns_config querylog filtering; do
    run /usr/bin/grep -q "/control/${endpoint}" "$MOCK_LOG"
    [ "$status" -ne 0 ]
  done
}

@test "configure is idempotent when AdGuard is already fully configured" {
  export MOCK_ADGUARD_DNS_INFO='{"upstream_dns":["https://security.cloudflare-dns.com/dns-query"],"upstream_dns_file":""}'
  export MOCK_ADGUARD_REWRITE_SETTINGS='{"enabled":true}'
  export MOCK_ADGUARD_REWRITES='[{"domain":"*.marx.home","answer":"192.168.31.22","enabled":true},{"domain":"adguard.marx.home","answer":"192.168.31.22","enabled":true}]'
  export MOCK_ADGUARD_QUERYLOG_CONFIG='{"enabled":true,"interval":604800000,"anonymize_client_ip":false,"ignored":[],"ignored_enabled":false}'
  export MOCK_ADGUARD_FILTERING_STATUS='{"enabled":true,"interval":24,"filters":[{"id":1,"enabled":true,"name":"AdGuard DNS filter","url":"https://adguardteam.github.io/HostlistsRegistry/assets/filter_1.txt","rules_count":10},{"id":2,"enabled":true,"name":"AdAway Default Blocklist","url":"https://adguardteam.github.io/HostlistsRegistry/assets/filter_2.txt","rules_count":10}],"whitelist_filters":[],"user_rules":[]}'

  run bash -c "printf 'admin\ns3cret-adguard\n' | bash \"$REPO_ROOT/adguard-home/configure.sh\" 2>&1"
  [ "$status" -eq 0 ]
  [[ "$output" == *"already"* ]]
  [[ "$output" == *"AdGuard Home configuration complete!"* ]]
  for endpoint in dns_config rewrite/add rewrite/update querylog/config/update filtering/add_url filtering/set_url filtering/config; do
    run /usr/bin/grep -q "/control/${endpoint}" "$MOCK_LOG"
    [ "$status" -ne 0 ]
  done
}

@test "configure converges rewrites, enables them, and preserves unmanaged entries" {
  export MOCK_ADGUARD_DNS_INFO='{"upstream_dns":["https://security.cloudflare-dns.com/dns-query"],"upstream_dns_file":""}'
  export MOCK_ADGUARD_QUERYLOG_CONFIG='{"enabled":true,"interval":604800000,"anonymize_client_ip":false,"ignored":[],"ignored_enabled":false}'
  export MOCK_ADGUARD_REWRITE_SETTINGS='{"enabled":false}'
  export MOCK_ADGUARD_REWRITES='[{"domain":"*.marx.home","answer":"192.168.31.99","enabled":true},{"domain":"celine.macbook.home","answer":"192.168.31.20","enabled":true}]'

  run bash -c "printf 'admin\ns3cret-adguard\n' | bash \"$REPO_ROOT/adguard-home/configure.sh\" 2>&1"
  [ "$status" -eq 0 ]
  /usr/bin/grep -q "/control/rewrite/settings/update" "$MOCK_LOG"
  /usr/bin/grep -q "/control/rewrite/update" "$MOCK_LOG"
  /usr/bin/grep -q '"answer": "192.168.31.99"' "$MOCK_LOG"
  /usr/bin/grep -q '"answer": "192.168.31.22"' "$MOCK_LOG"
  /usr/bin/grep -q "/control/rewrite/add" "$MOCK_LOG"
  run /usr/bin/grep -q "/control/rewrite/delete" "$MOCK_LOG"
  [ "$status" -ne 0 ]
  run /usr/bin/grep -q "celine.macbook.home" "$MOCK_LOG"
  [ "$status" -ne 0 ]
}

@test "configure enables filtering, updates disabled filters, adds missing ones, and keeps extra lists" {
  export MOCK_ADGUARD_DNS_INFO='{"upstream_dns":["https://security.cloudflare-dns.com/dns-query"],"upstream_dns_file":""}'
  export MOCK_ADGUARD_QUERYLOG_CONFIG='{"enabled":true,"interval":604800000,"anonymize_client_ip":false,"ignored":[],"ignored_enabled":false}'
  export MOCK_ADGUARD_REWRITES='[{"domain":"*.marx.home","answer":"192.168.31.22","enabled":true},{"domain":"adguard.marx.home","answer":"192.168.31.22","enabled":true}]'
  export MOCK_ADGUARD_FILTERING_STATUS='{"enabled":false,"interval":12,"filters":[{"id":1,"enabled":false,"name":"Old name","url":"https://adguardteam.github.io/HostlistsRegistry/assets/filter_1.txt","rules_count":10},{"id":9,"enabled":true,"name":"HaGeZi Pro","url":"https://raw.githubusercontent.com/hagezi/dns-blocklists/main/adblock/pro.txt","rules_count":100}],"whitelist_filters":[],"user_rules":[]}'

  run bash -c "printf 'admin\ns3cret-adguard\n' | bash \"$REPO_ROOT/adguard-home/configure.sh\" 2>&1"
  [ "$status" -eq 0 ]
  /usr/bin/grep -q "/control/filtering/config" "$MOCK_LOG"
  /usr/bin/grep -q '"interval": 12' "$MOCK_LOG"
  /usr/bin/grep -q "/control/filtering/set_url" "$MOCK_LOG"
  /usr/bin/grep -q "AdGuard DNS filter" "$MOCK_LOG"
  /usr/bin/grep -q "/control/filtering/add_url" "$MOCK_LOG"
  /usr/bin/grep -q "filter_2.txt" "$MOCK_LOG"
  run /usr/bin/grep -q "/control/filtering/remove_url" "$MOCK_LOG"
  [ "$status" -ne 0 ]
  run /usr/bin/grep -q "hagezi" "$MOCK_LOG"
  [ "$status" -ne 0 ]
}

@test "configure honors query log retention override and validates it" {
  export MOCK_ADGUARD_DNS_INFO='{"upstream_dns":["https://security.cloudflare-dns.com/dns-query"],"upstream_dns_file":""}'
  export MOCK_ADGUARD_REWRITES='[{"domain":"*.marx.home","answer":"192.168.31.22","enabled":true},{"domain":"adguard.marx.home","answer":"192.168.31.22","enabled":true}]'
  export ADGUARD_QUERYLOG_RETENTION_DAYS=14

  run bash -c "printf 'admin\ns3cret-adguard\n' | bash \"$REPO_ROOT/adguard-home/configure.sh\" 2>&1"
  [ "$status" -eq 0 ]
  /usr/bin/grep -q '"interval": 1209600000' "$MOCK_LOG"

  : > "$MOCK_LOG"
  export ADGUARD_QUERYLOG_RETENTION_DAYS=0
  run bash "$REPO_ROOT/adguard-home/configure.sh" 2>&1
  [ "$status" -ne 0 ]
  [[ "$output" == *"between 1 and 365"* ]]
  run /usr/bin/grep -q "/control/" "$MOCK_LOG"
  [ "$status" -ne 0 ]
}

@test "configure reuses a valid AdGuard session without prompting" {
  printf '# mock cookie\n' > "$ADGUARD_COOKIE_FILE"
  export MOCK_ADGUARD_DNS_INFO='{"upstream_dns":["https://security.cloudflare-dns.com/dns-query"],"upstream_dns_file":""}'
  export MOCK_ADGUARD_REWRITES='[{"domain":"*.marx.home","answer":"192.168.31.22","enabled":true},{"domain":"adguard.marx.home","answer":"192.168.31.22","enabled":true}]'
  export MOCK_ADGUARD_QUERYLOG_CONFIG='{"enabled":true,"interval":604800000,"anonymize_client_ip":false,"ignored":[],"ignored_enabled":false}'

  run bash -c "bash \"$REPO_ROOT/adguard-home/configure.sh\" < /dev/null 2>&1"
  [ "$status" -eq 0 ]
  run /usr/bin/grep -q "/control/login" "$MOCK_LOG"
  [ "$status" -ne 0 ]
}

@test "configure fails fast when the Caddy container is missing" {
  export MOCK_PCT_LIST=$'VMID       Status     Lock         Name\n103        running                 adguard'

  run bash "$REPO_ROOT/adguard-home/configure.sh" 2>&1
  [ "$status" -ne 0 ]
  [[ "$output" == *"Caddy container not found"* ]]
  run /usr/bin/grep -q "/control/" "$MOCK_LOG"
  [ "$status" -ne 0 ]
}

@test "configure fails clearly on login failure and API errors" {
  export MOCK_ADGUARD_DNS_INFO='{"upstream_dns":["1.1.1.1"],"upstream_dns_file":""}'
  export MOCK_ADGUARD_REWRITES='[{"domain":"*.marx.home","answer":"192.168.31.22","enabled":true},{"domain":"adguard.marx.home","answer":"192.168.31.22","enabled":true}]'

  export MOCK_ADGUARD_LOGIN_HTTP=401
  run bash -c "printf 'admin\nwrong\n' | bash \"$REPO_ROOT/adguard-home/configure.sh\" 2>&1"
  [ "$status" -ne 0 ]
  [[ "$output" == *"Login failed (HTTP 401)"* ]]
  run /usr/bin/grep -q "/control/dns_info" "$MOCK_LOG"
  [ "$status" -ne 0 ]

  : > "$MOCK_LOG"
  rm -f "$ADGUARD_COOKIE_FILE"
  export MOCK_ADGUARD_LOGIN_HTTP=200
  export MOCK_ADGUARD_DNS_CONFIG_HTTP=500
  run bash -c "printf 'admin\ns3cret-adguard\n' | bash \"$REPO_ROOT/adguard-home/configure.sh\" 2>&1"
  [ "$status" -ne 0 ]
  [[ "$output" == *"Failed to update upstream DNS (HTTP 500)"* ]]

  : > "$MOCK_LOG"
  rm -f "$ADGUARD_COOKIE_FILE"
  export MOCK_ADGUARD_DNS_CONFIG_HTTP=200
  export MOCK_ADGUARD_PUT_HTTP=500
  run bash -c "printf 'admin\ns3cret-adguard\n' | bash \"$REPO_ROOT/adguard-home/configure.sh\" 2>&1"
  [ "$status" -ne 0 ]
  [[ "$output" == *"Failed to update query log retention (HTTP 500)"* ]]
}
