#!/usr/bin/env bash
# With bash <(curl ...), the script and the interactive menu have separate inputs.
# Save the unread program from that same pipe before running it.
if [[ ${BASH_SOURCE[0]:-} == "$0" && -p $0 ]]; then
    (
        set -eu
        entry=$(mktemp -d /tmp/sing-box-entry.XXXXXXXX)
        trap 'rm -f -- "$entry/install.sh"; rmdir -- "$entry"' EXIT
        cat -- "$0" > "$entry/install.sh"
        if [[ $(head -n 1 "$entry/install.sh") != '#!/usr/bin/env bash' ||
              $(tail -n 1 "$entry/install.sh") != '# End of sing-box-yes manager' ]]; then
            echo '[ERR] install.sh 下载不完整。' >&2
            exit 1
        fi
        bash -n "$entry/install.sh"
        bash "$entry/install.sh" "$@"
    )
    exit $?
fi
#!/usr/bin/env bash
# sing-box-yes manager, maintained by TingTing1990. Original project: FranzKafkaYu/sing-box-yes.
set -Eeuo pipefail
umask 022
MANAGER_VERSION='0.1.2'
REPO='TingTing1990/sing-box-yes'
TEMPLATE_REV='063dd39182005bb31230891d2ddd5fef10045d0f'
TEMPLATE_SHA='8db49dadaa0d95a34e993adb3cfa0713d158b8d4933e2c29a60d1761f72a24b7'
# Public example from the pinned template, used only to reject reused example credentials.
SAMPLE_KEY='8JCsPssfgS8tiRwiMlhARg=='
SERVICE=sing-box.service
UNIT=/etc/systemd/system/sing-box.service
CORE=/usr/local/bin/sing-box
MANAGER=/usr/local/sbin/sing-box
CONF=/usr/local/etc/sing-box/config.json
LOGDIR=/usr/local/sing-box
STATE=/var/lib/sing-box-yes
RELEASES=/usr/local/lib/sing-box-yes
CRON=/etc/cron.d/sing-box-yes
LIMITS=$UNIT.d/50-sing-box-yes-limits.conf
ROTATE_NAME=sing-box-yes-logrotate
ROTATE_UNIT=/etc/systemd/system/$ROTATE_NAME
ROTATE_CONF=$STATE/logrotate.conf
LOCK=/run/sing-box-yes.lock
OWNER='TingTing1990/sing-box-yes:1'
SELF=${BASH_SOURCE[0]:-}
TMP='' STAGE='' NEXT='' LINKDIR='' UNDO=0

info() { printf '[INF] %s\n' "$*"; }
die() { printf '[ERR] %s\n' "$*" >&2; exit 1; }
exists() { [[ -e $1 || -L $1 ]]; }
prop() { systemctl show "$SERVICE" --property="$1" --value; }
load_state() {
    local value rc=0
    value=$(prop LoadState) || rc=$?
    if (( rc != 0 )) && [[ $rc != 4 || $value != not-found ]]; then return "$rc"; fi
    [[ -n $value ]] || return 1
    printf '%s\n' "$value"
}
safe_directory() {
    local directory=$1 mode
    if exists "$directory"; then
        [[ -d $directory && ! -L $directory && $(stat -c %u -- "$directory") == 0 ]] ||
            die "管理目录归属不符：$directory"
        mode=$(stat -c %a -- "$directory")
        (( (8#$mode & 022) == 0 )) || die "管理目录允许非 root 写入：$directory"
    fi
}
# Managed files live below /usr/local; protect missing destinations as well as existing ones.
check_local_directories() {
    local directory
    for directory in /usr /usr/local /usr/local/bin /usr/local/sbin /usr/local/lib /usr/local/etc \
        "$(dirname "$CONF")" "$LOGDIR" "$RELEASES"; do
        safe_directory "$directory"
    done
}
digest() { sha256sum < "$1" | cut -d' ' -f1; }
valid_version() { [[ $1 =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z]+([.-][0-9A-Za-z]+)*)?$ ]]; }
valid_id() { [[ $1 =~ ^v[0-9][0-9A-Za-z.-]*-[a-f0-9]{64}$ ]]; }
fetch() {
    curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
        --connect-timeout 15 --max-time 300 --retry 2 --output "$2" "$1"
}
tempdir() {
    if [[ -z $TMP ]]; then TMP=$(mktemp -d /var/tmp/sing-box-yes.XXXXXXXX); fi
}
lock() {
    umask 077
    exec 9>"$LOCK"
    umask 022
    flock -n 9 || die '另一个管理操作正在进行。'
}
owned() { [[ -f $STATE/owner && ! -L $STATE/owner && $(<"$STATE/owner") == "$OWNER" ]]; }
own_unit() { [[ -f $UNIT && ! -L $UNIT ]] && grep -Fxq "# Managed by $OWNER" "$UNIT"; }
own_manager() { [[ -f $MANAGER && ! -L $MANAGER ]] && grep -Fxq "# Managed by $OWNER" "$MANAGER"; }
own_cron() { [[ -f $CRON && ! -L $CRON ]] && grep -Fxq "# Managed by $OWNER" "$CRON"; }
# Managed by TingTing1990/sing-box-yes:1
current_release() {
    local target id
    [[ -L $CORE ]] || die "无法识别核心归属：$CORE"
    target=$(readlink -- "$CORE")
    id=${target#"$RELEASES"/}; id=${id%/sing-box}
    valid_id "$id" && [[ $target == "$RELEASES/$id/sing-box" && -x $target ]] ||
        die "核心链接没有指向本工具管理的发行包：$CORE"
    printf '%s\n' "$id"
}
verify_service() {
    local fragment command
    owned || die '当前实例不属于此管理器。'
    own_unit || die 'unit 来源与安装记录不符。'
    fragment=$(prop FragmentPath)
    [[ $fragment == "$UNIT" ]] || die "服务来源与记录不符：$fragment"
    command=$(prop ExecStart)
    [[ $command == *"path=$CORE ; argv[]=$CORE run -c $CONF ;"* ]] ||
        die '服务 ExecStart 已改变，请先核实其核心和配置路径。'
    current_release >/dev/null
}
ensure_tools() {
    local tool missing=0
    for tool in curl jq tar gzip diff cmp sha256sum; do command -v "$tool" >/dev/null || missing=1; done
    if [[ -f /etc/debian_version && ! -s /etc/ssl/certs/ca-certificates.crt ]]; then missing=1; fi
    if (( missing )); then
        if command -v apt-get >/dev/null; then
            apt-get update
            apt-get install -y --no-install-recommends ca-certificates curl jq tar gzip diffutils coreutils
        elif command -v dnf >/dev/null; then
            dnf install -y ca-certificates curl jq tar gzip diffutils coreutils
        elif command -v yum >/dev/null; then
            yum install -y ca-certificates curl jq tar gzip diffutils coreutils
        else die '需要 curl、jq、tar、gzip、diff、sha256sum 和系统 CA 证书。'; fi
    fi
}
prepare_release() {
    local requested=${1#v} api tag version arch name hash base url entry directory
    local -a members
    case "$(uname -m)" in x86_64|amd64) arch=amd64 ;; aarch64|arm64) arch=arm64 ;; *) die '当前仅支持 Linux amd64 和 arm64。' ;; esac
    api=https://api.github.com/repos/SagerNet/sing-box/releases
    tempdir
    if [[ -n $requested ]]; then
        valid_version "$requested" || die "无效的版本号：$1"
        api="$api/tags/v$requested"
    else api="$api/latest"; fi
    fetch "$api" "$TMP/release.json"
    tag=$(jq -er '.tag_name | strings' "$TMP/release.json") || die '无法从 GitHub 发行记录读取版本号。'
    version=${tag#v}
    valid_version "$version" && [[ $tag == "v$version" && ( -z $requested || $requested == "$version" ) ]] ||
        die 'GitHub 返回的版本与请求不符。'
    base=sing-box-$version-linux-$arch
    name=$base.tar.gz
    entry=$(jq -ce --arg name "$name" '[.assets[] | select(.name == $name)] | select(length == 1) | .[0]' "$TMP/release.json") ||
        die "无法在 $tag 的 linux-$arch 发行记录中找到唯一的安装包：$name"
    hash=$(jq -er '.digest | strings | select(test("^sha256:[a-f0-9]{64}$")) | ltrimstr("sha256:")' <<< "$entry") ||
        die "该版本没有可验证的官方 SHA-256：$name"
    url="https://github.com/SagerNet/sing-box/releases/download/$tag/$name"
    [[ $(jq -r '.browser_download_url' <<< "$entry") == "$url" ]] || die '官方资产下载地址不匹配。'
    NEXT="$tag-$hash"
    info "验证并准备 $tag / linux-$arch"
    fetch "$url" "$TMP/archive"
    [[ $(digest "$TMP/archive") == "$hash" ]] || die '发行包 SHA-256 不匹配。'
    mkdir -p -- "$RELEASES"
    STAGE=$(mktemp -d "$RELEASES/.stage.XXXXXXXX")
    members=("$base/sing-box")
    tar -tzf "$TMP/archive" > "$TMP/members"
    if grep -Fxq "$base/libcronet.so" "$TMP/members"; then members+=("$base/libcronet.so"); fi
    tar -xzf "$TMP/archive" -C "$STAGE" --no-same-owner --no-same-permissions --strip-components=1 -- "${members[@]}"
    chmod 0755 "$STAGE" "$STAGE/sing-box"
    if [[ -f $STAGE/libcronet.so ]]; then chmod 0644 "$STAGE/libcronet.so"; fi
    directory=$("$STAGE/sing-box" version)
    [[ ${directory%%$'\n'*} == "sing-box version $version" ]] || die '候选核心版本与发行包不一致。'
    if exists "$RELEASES/$NEXT"; then
        [[ -d $RELEASES/$NEXT && ! -L $RELEASES/$NEXT ]] || die '同名发行目录类型不符。'
        diff -qr "$STAGE" "$RELEASES/$NEXT" >/dev/null || die '同版本发行目录内容不符，已停止。'
    fi
}
publish_release() {
    if ! exists "$RELEASES/$NEXT"; then mv -T -- "$STAGE" "$RELEASES/$NEXT"; STAGE=''; fi
}
switch_core() {
    valid_id "$1" && [[ -x $RELEASES/$1/sing-box ]] || die '无法切换至指定核心。'
    LINKDIR=$(mktemp -d "$(dirname "$CORE")/.sing-box-link.XXXXXXXX")
    ln -s -- "$RELEASES/$1/sing-box" "$LINKDIR/core"
    mv -Tf -- "$LINKDIR/core" "$CORE"
    rmdir -- "$LINKDIR"; LINKDIR=''
}
discard_release() {
    local id=$1
    valid_id "$id" || die '无效的发行目录名。'
    [[ ! -L $RELEASES/$id ]] || die '发行目录被替换为符号链接。'
    [[ $(readlink -- "$CORE" || :) != "$RELEASES/$id/sing-box" ]] || die '拒绝移除当前核心。'
    rm -f -- "$RELEASES/$id/sing-box" "$RELEASES/$id/libcronet.so"
    if [[ -d $RELEASES/$id ]]; then rmdir --ignore-fail-on-non-empty -- "$RELEASES/$id"; fi
}
# Install beside the destination and rename on the same filesystem.
atomic_file() {
    local source=$1 dest=$2 mode=$3
    LINKDIR=$(mktemp -d "$(dirname "$dest")/.sing-box-write.XXXXXXXX")
    install -m "$mode" -- "$source" "$LINKDIR/file"
    mv -Tf -- "$LINKDIR/file" "$dest"
    rmdir -- "$LINKDIR"; LINKDIR=''
}
write_unit() {
    cat <<EOF
# Managed by $OWNER
[Unit]
Description=sing-box Service
Documentation=https://sing-box.sagernet.org/
After=network.target nss-lookup.target
[Service]
Type=simple
WorkingDirectory=/
ExecStart=$CORE run -c $CONF
Restart=on-failure
RestartSec=5s
LimitNOFILE=1000000
[Install]
WantedBy=multi-user.target
EOF
}
check_protection_paths() {
    local file name fragment
    safe_directory "$UNIT.d"
    for file in "$LIMITS" "$ROTATE_CONF" "$ROTATE_UNIT.service" "$ROTATE_UNIT.timer"; do
        if exists "$file"; then
            [[ -f $file && ! -L $file && $(stat -c %u -- "$file") == 0 ]] &&
                grep -Fxq "# Managed by $OWNER" "$file" || die "已有其他来源的保护文件：$file"
        fi
    done
    for name in "$ROTATE_NAME.service" "$ROTATE_NAME.timer"; do
        fragment=$(systemctl show "$name" -p FragmentPath --value) || {
            [[ $? == 4 && -z $fragment ]] || die "无法检查 systemd 单元：$name"
        }
        [[ -z $fragment || $fragment == "/etc/systemd/system/$name" ]] || die "已有其他来源的 systemd 单元：$fragment"
    done
}
ensure_logrotate() {
    if [[ -x /usr/sbin/logrotate ]]; then return; fi
    if command -v apt-get >/dev/null; then
        apt-get update
        apt-get install -y --no-install-recommends logrotate
    elif command -v dnf >/dev/null; then dnf install -y logrotate
    elif command -v yum >/dev/null; then yum install -y logrotate
    else die '默认文件日志轮转需要 logrotate。'; fi
    [[ -x /usr/sbin/logrotate ]] || die '无法找到 /usr/sbin/logrotate。'
}
install_protection() {
    local file
    check_protection_paths
    tempdir
    cat > "$TMP/${LIMITS##*/}" <<EOF
# Managed by $OWNER
[Unit]
StartLimitIntervalSec=60s
StartLimitBurst=5
EOF
    cat > "$TMP/logrotate.conf" <<EOF
# Managed by $OWNER
$LOGDIR/sing-box.log {
    size 25M
    rotate 3
    compress
    copytruncate
    missingok
    notifempty
}
EOF
    cat > "$TMP/$ROTATE_NAME.service" <<EOF
# Managed by $OWNER
[Unit]
Description=Rotate the default sing-box log
ConditionPathExists=$LOGDIR/sing-box.log
[Service]
Type=oneshot
ExecStart=/usr/bin/flock -n -E 75 $LOCK /usr/sbin/logrotate -s $STATE/logrotate.status $ROTATE_CONF
SuccessExitStatus=75
EOF
    cat > "$TMP/$ROTATE_NAME.timer" <<EOF
# Managed by $OWNER
[Unit]
Description=Check the default sing-box log every 15 minutes
[Timer]
OnCalendar=*-*-* *:00/15:00
[Install]
WantedBy=timers.target
EOF
    mkdir -p -- "$UNIT.d"
    for file in "$LIMITS" "$ROTATE_CONF" "$ROTATE_UNIT.service" "$ROTATE_UNIT.timer"; do
        if ! cmp -s -- "$TMP/${file##*/}" "$file"; then atomic_file "$TMP/${file##*/}" "$file" 0644; fi
    done
    systemctl daemon-reload
    systemctl enable --now "$ROTATE_NAME.timer"
    systemctl is-active --quiet "$ROTATE_NAME.timer" || die '日志轮转定时器未启动。'
    [[ $(prop StartLimitIntervalUSec) == '1min' && $(prop StartLimitBurst) == 5 ]] ||
        die '实际启动限频不是 60 秒/5 次，请用 systemctl cat sing-box.service 检查其他覆盖项。'
}
check_as_service() (
    exec 9>&-
    local binary=$1 config=$2 wd=/ user='' group='' rc
    local -a run=()
    if owned && own_unit; then
        wd=$(prop WorkingDirectory); user=$(prop User); group=$(prop Group)
    fi
    cd -- "${wd:-/}"
    if [[ -n $user && $user != root || -n $group ]]; then
        run=(runuser -u "${user:-root}")
        if [[ -n $group ]]; then run+=(-g "$group"); fi
        run+=(--)
    fi
    "${run[@]}" "$binary" check -c "$config" || {
        rc=$?
        printf '[ERR] 配置检查未通过：%s\n' "$config" >&2
        return "$rc"
    }
)
live_pid() {
    local pid
    systemctl is-active --quiet "$SERVICE" || return 1
    pid=$(prop MainPID) || return 1
    [[ $pid =~ ^[1-9][0-9]*$ && /proc/$pid/exe -ef $CORE ]] || return 1
    printf '%s\n' "$pid"
}
wait_healthy() {
    local i pid last='' stable=0
    for ((i=0; i<12; i++)); do
        pid=$(live_pid) || pid=''
        if [[ -n $pid && $pid == "$last" ]]; then stable=$((stable+1)); else stable=0; fi
        if (( stable >= 2 )); then return 0; fi
        last=$pid; sleep 1
    done
    die "服务未稳定运行，查看 journalctl -u $SERVICE"
}
template_source() {
    local source
    source=$(dirname "$SELF")/shadowsocks2022/server_config.json
    if [[ ! -f $source ]]; then
        source="$TMP/template"
        fetch "https://raw.githubusercontent.com/$REPO/$TEMPLATE_REV/shadowsocks2022/server_config.json" "$source" || return 1
    fi
    [[ $(digest "$source") == "$TEMPLATE_SHA" ]] || return 1
    printf '%s\n' "$source"
}
# A reused root service configuration may contain credentials and controls startup.
check_config_path() {
    local path=$CONF mode
    [[ -f $path ]] || die "配置文件不存在或不是普通文件：$path"
    while [[ $path != / ]]; do
        [[ ! -L $path && $(stat -c %u -- "$path") == 0 ]] ||
            die "配置路径需要 root 所有且不能使用符号链接：$path"
        mode=$(stat -c %a -- "$path")
        (( (8#$mode & 022) == 0 )) || die "配置路径允许组或其他用户写入：$path"
        if [[ $path == "$CONF" ]]; then
            [[ -f $path ]] || die "已有配置不是普通文件：$path"
            if (( (8#$mode & 044) != 0 )); then
                printf '[WARN] 配置允许组或其他用户读取，请核实密钥访问权限：%s\n' "$path" >&2
            fi
        else
            [[ -d $path ]] || die "配置父路径不是目录：$path"
        fi
        path=$(dirname -- "$path")
    done
}
# The core validates and formats JSONC, retaining comments. Match whole JSON
# strings first so that comment markers in passwords, URLs and paths survive.
config_json() {
    "$1" format -c "$CONF" | jq -Rsc '
        gsub("(?<quoted>\"(?:[^\"\\\\]|\\\\.)*\")|//[^\r\n]*|/\\*(?:[^*]|\\*(?!/))*\\*/"; .quoted // " ")
        | fromjson'
}
check_existing_config() {
    local binary=$1
    check_config_path
    (
        cd / || exit 1
        config_json "$binary" |
            jq -e --arg sample "$SAMPLE_KEY" '
                all(.inbounds[]? | .. | objects | select(.type == "shadowsocks") |
                    (.password?, .users[]?.password?) | strings; . != $sample)
            ' >/dev/null
    ) || die '复用配置未通过检查，请核对配置格式及 Shadowsocks 公开示例密钥。'
}
make_config() {
    local source key
    tempdir
    source=$(template_source) || die '无法验证配置模板。'
    key=$("$STAGE/sing-box" generate rand 16 --base64)
    [[ $key =~ ^[A-Za-z0-9+/]{22}==$ ]] || die '生成 SS2022 密钥失败。'
    # The secret is passed over stdin rather than a process argument.
    printf '%s' "$key" | jq -Rse --arg sample "$SAMPLE_KEY" --slurpfile config "$source" '
        . as $key | $config[0] |
        if (.inbounds | length) == 1 and .inbounds[0].type == "shadowsocks"
            and .inbounds[0].method == "2022-blake3-aes-128-gcm" and .inbounds[0].password == $sample
        then .inbounds[0].password = $key
        else error("模板已变化，请核对 SS2022 密钥生成方式") end
    ' > "$TMP/config"
    chmod 0600 "$TMP/config"
}
journal() {
    printf '%s\n' "$@" > "$STATE/.pending.new"
    mv -Tf -- "$STATE/.pending.new" "$STATE/pending"
}
check_removal_targets() {
    local id=$1
    check_protection_paths
    if exists "$UNIT"; then own_unit || die "保留非本工具 unit：$UNIT"; fi
    if exists "$MANAGER"; then own_manager || die "保留非本工具入口：$MANAGER"; fi
    if exists "$CRON"; then own_cron || die "保留非本工具任务：$CRON"; fi
    if exists "$CORE"; then [[ $(current_release) == "$id" ]] || die '核心路径已变化。'; fi
}
remove_files() {
    local id=$1
    check_removal_targets "$id"
    systemctl daemon-reload
    if exists "$ROTATE_UNIT.timer"; then
        systemctl disable --now "$ROTATE_NAME.timer"
    fi
    if exists "$ROTATE_UNIT.service"; then systemctl stop "$ROTATE_NAME.service"; fi
    rm -f -- "$ROTATE_UNIT.timer" "$ROTATE_UNIT.service" "$ROTATE_CONF" "$STATE/logrotate.status"
    if exists "$LIMITS" || { [[ -d $UNIT.d && -f $STATE/pending ]] && [[ $(head -n 1 "$STATE/pending") == install ]]; }; then
        rm -f -- "$LIMITS"
        rmdir --ignore-fail-on-non-empty -- "$UNIT.d"
    fi
    if exists "$UNIT"; then
        [[ $(prop FragmentPath) == "$UNIT" ]] || die '服务来源已变化，停止清理。'
        systemctl stop "$SERVICE"
        systemctl disable "$SERVICE"
        systemctl reset-failed "$SERVICE" 2>/dev/null || :
        rm -- "$UNIT"
        if exists "$UNIT.d"; then info "保留了自定义目录 $UNIT.d，重新安装前请检查。"; fi
    fi
    systemctl daemon-reload
    rm -f -- "$CORE" "$MANAGER" "$CRON"
    discard_release "$id"
    rm -f -- "$STATE/owner"
    rm -f -- "$STATE/pending"
    rmdir --ignore-fail-on-non-empty -- "$STATE" "$RELEASES"
}
recover() {
    local -a j
    [[ -e $STATE/pending ]] || return 0
    mapfile -t j < "$STATE/pending"
    [[ ${#j[@]} == 4 ]] || die '恢复记录无效。'
    valid_id "${j[2]}" || die '恢复记录中的版本无效。'
    if ! owned; then
        if [[ ( ${j[0]} == install || ${j[0]} == remove ) && ${j[1]} == - && ${j[3]} == inactive ]] &&
            ! exists "$STATE/owner" && ! exists "$CORE" && ! exists "$UNIT"; then
            if exists "$MANAGER"; then
                if [[ ${j[0]} != install ]] || ! own_manager; then die '恢复记录与现有管理入口不符。'; fi
            fi
            if [[ ${j[0]} == install ]]; then rm -f -- "$STATE/.owner.new"; fi
            rm -- "$STATE/pending"
            rmdir --ignore-fail-on-non-empty -- "$STATE"
            info '先前操作已恢复，配置和日志保留。'
            return 0
        fi
        die '恢复记录缺少归属信息。'
    fi
    case ${j[0]} in
        install|remove) remove_files "${j[2]}" ;;
        update)
            valid_id "${j[1]}" && [[ ${j[3]} == active || ${j[3]} == inactive ]] || die '升级恢复记录无效。'
            local cur
            verify_service
            cur=$(current_release)
            [[ $cur == "${j[1]}" || $cur == "${j[2]}" ]] || die '核心路径与恢复记录不符。'
            if [[ $cur != "${j[1]}" ]]; then switch_core "${j[1]}"; fi
            if [[ ${j[3]} == active ]]; then
                if ! live_pid >/dev/null; then
                    check_config_path
                    systemctl reset-failed "$SERVICE"
                    systemctl restart "$SERVICE"
                fi
                wait_healthy
            fi
            discard_release "${j[2]}"
            rm -- "$STATE/pending" ;;
        *) die '未知恢复记录。' ;;
    esac
    info '先前操作已恢复，配置和日志保留。'
}
clean_linkdir() {
    if [[ -n $LINKDIR ]]; then rm -f -- "$LINKDIR/file" "$LINKDIR/core"; rmdir -- "$LINKDIR"; fi
}
recover_on_exit() (
    local LINKDIR=''
    trap clean_linkdir EXIT
    set -e
    recover
)
cleanup() {
    local rc=$?
    trap - EXIT INT TERM HUP
    set +e
    if (( UNDO )) && [[ -f $STATE/pending ]]; then
        local recovery_status
        recover_on_exit
        recovery_status=$?
        if (( recovery_status != 0 )); then printf '[ERR] 自动恢复未完成，修正故障后运行 recover。\n' >&2; fi
        rc=1
    fi
    if [[ -n $STAGE ]]; then rm -f -- "$STAGE/sing-box" "$STAGE/libcronet.so"; rmdir -- "$STAGE"; fi
    clean_linkdir
    if [[ -n $TMP && $TMP == /var/tmp/sing-box-yes.* && -d $TMP && ! -L $TMP ]]; then rm -rf -- "$TMP"; fi
    exit "$rc"
}
install_service() {
    local requested=$1 load confsource
    if owned; then verify_service; info '已安装；升级请使用 update。'; return 0; fi
    load=$(load_state)
    [[ $load == not-found ]] || die "已存在同名服务 ($load)，未接管。"
    local file
    if exists "$MANAGER"; then own_manager || die "已有其他管理入口：$MANAGER"; fi
    for file in "$CORE" "$UNIT" "$CRON" "$UNIT.d" "$ROTATE_UNIT.timer" "$ROTATE_UNIT.service" "$ROTATE_CONF"; do
        ! exists "$file" || die "已有文件，未接管：$file"
    done
    if exists "$STATE/owner"; then die '已有其他来源的管理记录。'; fi
    check_protection_paths
    ensure_tools; ensure_logrotate; prepare_release "$requested"
    install -d -m 0700 -- "$STATE"
    mkdir -p -- "$(dirname "$CONF")" "$(dirname "$CORE")" "$(dirname "$MANAGER")" "$LOGDIR"
    if exists "$CONF"; then
        check_existing_config "$STAGE/sing-box"
        confsource=$CONF
    else make_config; confsource=$TMP/config; fi
    check_as_service "$STAGE/sing-box" "$confsource"
    write_unit > "$TMP/unit"
    journal install - "$NEXT" inactive
    printf '%s\n' "$OWNER" > "$STATE/.owner.new"
    mv -Tf -- "$STATE/.owner.new" "$STATE/owner"
    UNDO=1
    publish_release
    if [[ $confsource != "$CONF" ]]; then atomic_file "$confsource" "$CONF" 0600; fi
    switch_core "$NEXT"
    atomic_file "$SELF" "$MANAGER" 0755
    atomic_file "$TMP/unit" "$UNIT" 0644
    install_protection
    systemctl enable "$SERVICE"
    systemctl start "$SERVICE"
    wait_healthy
    rm -- "$STATE/pending"; UNDO=0
    info "安装成功。服务配置：$CONF"
}
update_service() {
    local requested=$1 old active
    verify_service
    check_config_path
    old=$(current_release)
    ensure_tools; prepare_release "$requested"
    check_as_service "$STAGE/sing-box" "$CONF"
    if [[ $old == "$NEXT" ]]; then publish_release; info '已安装此版本，配置检查通过。'; return 0; fi
    active=$(prop ActiveState)
    case $active in active|inactive) ;; failed) active=inactive ;; *) die "服务处于过渡状态：$active" ;; esac
    journal update "$old" "$NEXT" "$active"; UNDO=1
    publish_release; switch_core "$NEXT"
    if [[ $active == active ]]; then systemctl restart "$SERVICE"; wait_healthy; fi
    rm -- "$STATE/pending"; UNDO=0
    discard_release "$old"
    info "核心已升级：${NEXT%-*}。配置及服务自启设置保留。"
}
uninstall_service() {
    if ! owned; then
        local load
        load=$(load_state)
        if [[ $load == not-found ]] && ! exists "$CORE" && ! exists "$UNIT" && ! exists "$STATE/owner"; then
            if exists "$MANAGER"; then own_manager || die "已有其他管理入口：$MANAGER"; rm -- "$MANAGER"; fi
            info '未安装服务。'; return
        fi
        die '检测到其他来源的安装，未卸载。'
    fi
    verify_service
    local id
    id=$(current_release)
    check_removal_targets "$id"
    journal remove - "$id" inactive
    remove_files "$id"
    info "已卸载程序。保留配置 $CONF 和日志。"
}
log_path() (
    local wd
    check_config_path
    wd=$(prop WorkingDirectory) || return 1
    cd -- "${wd:-/}" || return 1
    config_json "$CORE" | jq -er 'if .log.disabled == true then error("日志已禁用") else (.log.output // "") end'
)
file_target() {
    local file=$1 wd
    if [[ $file != /* ]]; then wd=$(prop WorkingDirectory); file="${wd%/}/$file"; fi
    printf '%s\n' "$file"
}
clear_log() {
    local path size state pid fd=''
    path=$(log_path)
    [[ -n $path ]] || die '当前使用 journald，没有配置文件日志。'
    path=$(file_target "$path")
    if [[ -n $1 && $1 != "$path" ]]; then die "指定路径与服务配置不符：$path"; fi
    [[ -f $path && ! -L $path ]] || die "无法清理此日志：$path"
    size=$(stat -c %s -- "$path")
    if (( size <= 25*1024*1024 )); then info '日志未超过 25 MiB。'; return; fi
    state=$(prop ActiveState)
    case $state in
        active)
            pid=$(live_pid) || die '无法确认运行中的 sing-box 进程，已保留日志。'
            for fd in "/proc/$pid/fd/"*; do
                if [[ $fd -ef $path ]]; then break; fi
            done
            [[ $fd -ef $path ]] || die "运行中的 sing-box 未打开配置指定的日志，已保留：$path" ;;
        inactive|failed) ;;
        *) die "服务状态为 $state，稍后再清理日志。" ;;
    esac
    dd if=/dev/null "of=$path" conv=nocreat oflag=nofollow,nonblock status=none
    info "日志已清理：$path"
}
cron_enable() {
    command -v crontab >/dev/null || die '请先安装并启用 cron/crond。'
    systemctl is-active --quiet cron.service || systemctl is-active --quiet crond.service || die 'cron/crond 未运行。'
    local path
    path=$(log_path); [[ -n $path ]] || die '当前使用 journald。'
    if exists "$CRON"; then own_cron || die '同名计划任务属于其他程序。'; fi
    tempdir
    printf '# Managed by %s\nPATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin\n0 0 * * 6 root %s clear >/dev/null\n' "$OWNER" "$MANAGER" > "$TMP/cron"
    atomic_file "$TMP/cron" "$CRON" 0644
}
status() {
    local snapshot rc=0 key value load='' state='' enabled='' pid='' since='' runtime rss version managed=0
    local green='' yellow='' red='' plain='' color
    if [[ -t 1 && ${TERM:-} != dumb && -z ${NO_COLOR:-} ]]; then
        green=$'\033[0;32m'; yellow=$'\033[0;33m'; red=$'\033[0;31m'; plain=$'\033[0m'
    fi
    snapshot=$(systemctl show "$SERVICE" -p LoadState -p ActiveState -p UnitFileState -p MainPID -p ActiveEnterTimestamp) || rc=$?
    while IFS='=' read -r key value; do
        case $key in
            LoadState) load=$value ;; ActiveState) state=$value ;; UnitFileState) enabled=$value ;;
            MainPID) pid=$value ;; ActiveEnterTimestamp) since=$value ;;
        esac
    done <<< "$snapshot"
    if [[ $load == not-found && ( $rc == 0 || $rc == 4 ) ]]; then
        printf '[INF] sing-box状态: %s未安装%s\n' "$red" "$plain"; return 0
    fi
    if [[ $rc != 0 || -z $load || -z $state ]]; then
        printf '[WARN] 无法读取 sing-box 的 systemd 状态。\n' >&2; return 1
    fi
    if owned; then
        if (current_release) >/dev/null 2>&1; then
            managed=1
            if version=$("$CORE" version 2>/dev/null) && [[ -n $version ]]; then
                printf '%s[INF] 版本信息:%s%s\n' "$green" "$version" "$plain"
            else
                printf '[WARN] 无法读取核心版本：%s\n' "$CORE" >&2
            fi
        else
            printf '[WARN] 核心链接或发行目录异常：%s\n' "$CORE" >&2
        fi
    fi
    color=$yellow
    case $state in
        active) state=已运行; color=$green ;; inactive) state=未运行 ;; failed) state=运行失败; color=$red ;;
        activating) state=正在启动 ;; deactivating) state=正在停止 ;; reloading) state=正在重载 ;;
    esac
    printf '[INF] sing-box状态: %s%s%s\n' "$color" "$state" "$plain"
    case $enabled in
        enabled) enabled=是; color=$green ;; disabled) enabled=否; color=$red ;;
        *) enabled=${enabled:-未知}; color=$yellow ;;
    esac
    printf '[INF] sing-box是否开机自启: %s%s%s\n' "$color" "$enabled" "$plain"
    if [[ $pid =~ ^[1-9][0-9]*$ ]]; then
        runtime=$(LC_ALL=C SYSTEMD_COLORS=0 systemctl --no-pager --full --lines=0 status "$SERVICE" |
            sed -n 's/^[[:space:]]*Active:.* since //p') || runtime=''
        rss=$(awk '/^VmRSS:/ { print $2, $3 }' "/proc/$pid/status" 2>/dev/null) || rss=''
        printf '%s[INF] #####################\n[INF] 进程ID:%s\n' "$green" "$pid"
        printf '[INF] 运行时长：%s\n[INF] 内存占用:%s\n' "${runtime:-${since:-未知}}" "${rss:-未知}"
        printf '[INF] #####################%s\n' "$plain"
    fi
    if (( managed )); then
        printf '%s[INF] 配置文件路径:%s\n[INF] 可执行文件路径:%s%s\n' "$green" "$CONF" "$CORE" "$plain"
    fi
}
usage() {
    printf 'sing-box-yes %s\n' "$MANAGER_VERSION"
    printf '%s\n' 'sing-box install|update [版本号]' 'sing-box start|stop|restart|status|check|enable|disable' \
        'sing-box log|clear [配置中的日志路径]|auto-clear-on|auto-clear-off' \
        'sing-box uninstall|recover' 'sing-box manager-update    更新管理脚本' \
        'sing-box protect           为现有安装启用启动限频和默认文件日志轮转'
}
update_manager() {
    local source=$SELF version
    own_manager || die '无法确认管理入口归属。'
    if [[ $source -ef $MANAGER ]]; then
        tempdir
        source="$TMP/manager"
        fetch "https://raw.githubusercontent.com/$REPO/main/install.sh" "$source"
    fi
    if [[ $(tail -n 1 "$source") != '# End of sing-box-yes manager' ]] ||
        ! grep -Fxq "# Managed by $OWNER" "$source" ||
        ! grep -Fxq "REPO='$REPO'" "$source" || ! bash -n "$source"; then
        die '管理脚本不完整或来源不匹配，已保留当前版本。'
    fi
    if cmp -s -- "$source" "$MANAGER"; then info '管理脚本已是此版本。'; return; fi
    if ! version=$(bash "$source" --version) || ! valid_version "$version"; then
        die '新管理脚本无法报告有效版本，已保留当前版本。'
    fi
    atomic_file "$source" "$MANAGER" 0755
    info "管理脚本已更新：$version"
}
menu_screen() {
    local green='' plain=''
    if [[ -t 1 && ${TERM:-} != dumb && -z ${NO_COLOR:-} ]]; then
        green=$'\033[32m'; plain=$'\033[0m'
    fi
    cat <<EOF

  ${green}sing-box-v${MANAGER_VERSION} 管理脚本${plain}
  ${green}0.${plain} 退出脚本
————————————————
  ${green}1.${plain} 安装 sing-box 服务
  ${green}2.${plain} 更新 sing-box 核心
  ${green}3.${plain} 卸载 sing-box 服务
  ${green}4.${plain} 启动 sing-box 服务
  ${green}5.${plain} 停止 sing-box 服务
  ${green}6.${plain} 重启 sing-box 服务
  ${green}7.${plain} 查看 sing-box 状态
  ${green}8.${plain} 查看 sing-box 日志（Ctrl+C 返回）
  ${green}9.${plain} 清除 sing-box 日志
  ${green}A.${plain} 检查 sing-box 配置
————————————————
  ${green}B.${plain} 设置 sing-box 开机自启
  ${green}C.${plain} 取消 sing-box 开机自启
  ${green}D.${plain} 设置 sing-box 定时清除日志
  ${green}E.${plain} 取消 sing-box 定时清除日志

EOF
    bash "$SELF" status || :
}
menu() {
    local choice cmd
    menu_screen
    while true; do
        read -r -p '请输入选择 [0-E]（回车重显菜单）：' choice || return 0
        case ${choice^^} in
            0) return ;; 1) cmd=install ;; 2) cmd=update ;; 3) cmd=uninstall ;;
            4) cmd=start ;; 5) cmd=stop ;; 6) cmd=restart ;; ''|7) menu_screen; continue ;; 8) cmd=log ;;
            9) cmd=clear ;; A) cmd=check ;; B) cmd=enable ;; C) cmd=disable ;;
            D) cmd=auto-clear-on ;; E) cmd=auto-clear-off ;;
            *) printf '[ERR] 请输入 0–9 或 A–E。\n' >&2; continue ;;
        esac
        trap ':' INT
        bash "$SELF" "$cmd" || { [[ $? == 130 ]] || printf '[ERR] 操作失败。\n' >&2; }
        trap 'exit 130' INT
        if [[ ! -f $SELF ]]; then return; fi
    done
}
main() {
    local cmd=${1:-} arg=${2:-} path
    case $cmd in -h|--help|help) usage; return ;; --version) echo "$MANAGER_VERSION"; return ;; esac
    require_host
    trap cleanup EXIT
    trap 'exit 130' INT; trap 'exit 143' TERM; trap 'exit 129' HUP
    if [[ ! -f $SELF ]]; then
        die '无法读取 install.sh；请使用仓库的 bash <(curl ...) 命令。'
    fi
    SELF=$(realpath -- "$SELF")
    case $cmd in
        '') if ! exists "$MANAGER"; then
                ( lock
                  if ! exists "$MANAGER" && ! exists "$CORE" && ! exists "$UNIT" &&
                     ! exists "$STATE" && [[ $(load_state) == not-found ]]; then
                      check_local_directories
                      mkdir -p -- "$(dirname "$MANAGER")"
                      atomic_file "$SELF" "$MANAGER" 0755
                  fi
                )
            fi
            menu; return ;;
        install|update)
            [[ $# -le 2 ]] || die '版本参数过多。'
            if [[ $# == 2 ]]; then valid_version "${arg#v}" || die '无效的版本号。'; fi ;;
        clear) [[ $# -le 2 ]] || die 'clear 最多接收一个路径。' ;;
        status|log|check|start|stop|restart|enable|disable|auto-clear-on|auto-clear-off|uninstall|recover|manager-update|protect)
            [[ $# == 1 ]] || die '参数过多。' ;;
        *) usage >&2; exit 2 ;;
    esac
    safe_directory "$STATE"
    if exists "$STATE/migrating" || exists "$STATE/legacy"; then
        die '检测到接管版的状态记录；请使用原管理器管理此实例。'
    fi
    if [[ $cmd != status ]] || owned; then check_local_directories; fi
    case $cmd in
        status) status; return ;;
        log) verify_service
            if ! path=$(log_path); then
                printf '[WARN] 无法取得文件日志路径，转到 %s 的 systemd 日志。\n' "$SERVICE" >&2
                path=''
            fi
            if [[ -n $path ]]; then
                exec tail -v -n 100 -F -- "$(file_target "$path")"
            else
                exec journalctl -u "$SERVICE" -n 100 -f
            fi
            ;;
        check) verify_service; check_config_path; check_as_service "$CORE" "$CONF"; info "配置检查通过：$CONF"; return ;;
    esac
    lock
    if [[ $cmd == manager-update ]]; then
        [[ ! -e $STATE/pending ]] || die '有未完成的操作，请先运行 sing-box recover。'
        update_manager
        return
    fi
    if [[ -f $STATE/pending ]]; then
        recover
        if [[ $cmd == recover ]]; then return 0; fi
    fi
    case $cmd in
        install) install_service "$arg" ;;
        update) update_service "$arg" ;;
        uninstall) uninstall_service ;;
        recover) info '没有待恢复的操作。' ;;
        protect)
            verify_service
            check_protection_paths
            ensure_logrotate
            install_protection
            info '启动限频和默认文件日志轮转已生效。'
            ;;
        *) verify_service
            case $cmd in
                start|restart)
                    check_config_path
                    check_as_service "$CORE" "$CONF"
                    systemctl "$cmd" "$SERVICE"
                    wait_healthy
                    if [[ $cmd == restart ]]; then info 'sing-box 服务已重启，运行正常。'
                    else info 'sing-box 服务已启动，运行正常。'; fi ;;
                stop) systemctl stop "$SERVICE"; info 'sing-box 服务已停止。' ;;
                enable) systemctl enable "$SERVICE"; info '已设置 sing-box 开机自启。' ;;
                disable) systemctl disable "$SERVICE"; info '已取消 sing-box 开机自启。' ;;
                clear) clear_log "$arg" ;;
                auto-clear-on) cron_enable; info '已启用定时清理：每周六 00:00 检查，文件日志超过 25 MiB 时清空。' ;;
                auto-clear-off)
                    if exists "$CRON"; then own_cron || die '同名任务属于其他程序。'; rm -- "$CRON"; fi
                    info '定时清理已关闭。' ;;
            esac ;;
    esac
}
require_host() {
    if [[ $EUID != 0 || $(uname -s) != Linux || ! -d /run/systemd/system ]] || ! command -v systemctl >/dev/null; then
        die '需要 root 权限及运行中的 Linux/systemd。'
    fi
}
if [[ ${BASH_SOURCE[0]:-} == "$0" || -z ${BASH_SOURCE[0]:-} ]]; then main "$@"; fi
# End of sing-box-yes manager
