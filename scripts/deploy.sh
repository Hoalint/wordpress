#!/usr/bin/env bash
#
# deploy.sh —— 从零重建一台 WordPress 服务器
#
# 初始状态：ubuntu 系统（22.04 以上）；root/sudo 执行脚本
# 结束状态：curl http 返回 200，(有证书) curl https 返回 200
#
# 分层（详见 doc/design/从零重建-设计讨论.md 第二节）：
#   1. 体检     只读探测，随便跑，零风险  (update:更完善的体检在get_status.sh，deploy中只保留必要的)      
#   2. 装机器   装 docker、建目录   ← 本次只实现这一层
#   3. 生成配置 .env → nginx.conf / docker-compose.yml
#   4. 起服务   docker compose up -d（无域名模式停在这一步）
#   5. 签证书   certbot webroot 签发 + --deploy-hook 拷贝
#   6. 验收     curl 断言
#
# 流水式行动记录（原始笔记，仅供参考）：
#   操作：设置环境变量 / 环境变量渲染路径
#   操作：生成自签名证书，写到 nginx 读取的路径（比如 /etc/nginx/ssl/$DOMAIN.crt）
#   docker compose up -d      # nginx 正常启动，加载的是占位证书
#                             # *如果之前没有拿到域名就停在这一步
#   操作：certbot webroot 签发真证书到 /etc/letsencrypt/live/
#   操作：用 certbot 的 --deploy-hook 把真证书拷到 nginx 读取的路径
#   reload，证书问题解决。

log() {
    # "[等级]" "信息"
    local level="$1"
    shift || true
    printf '[%s] %s\n' "$level" "$*"
}

# ---------------------------------------------------------------------------
# 常量与公共入口
#
#   `: "${X:=默认}"` 的写法 = 环境变量优先，没给才用默认。
#   这样测试时能覆盖，例如故意把主源指到一个坏域名，验证回退路径：
#     DOCKER_REPO_PRIMARY=https://example.invalid/linux/ubuntu bash scripts/test.sh install
# ---------------------------------------------------------------------------
: "${DOCKER_REPO_PRIMARY:=https://download.docker.com/linux/ubuntu}"
: "${DOCKER_REPO_BACKUP:=https://mirrors.aliyun.com/docker-ce/linux/ubuntu}"

DOCKER_KEYRING="/etc/apt/keyrings/docker.asc"
DOCKER_LIST="/etc/apt/sources.list.d/docker.list"
DOCKER_PKGS=(docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin)

# 所有 apt 调用的公共参数。统一从 apt_get() 走，保证"撞锁就排队"这条策略只有一处。
#   DPkg::Lock::Timeout=120  unattended-upgrades 持锁时排队等它，而不是当场失败
#   Acquire::Retries=3       网络抖动时自动重试
APT_OPTS=(-o DPkg::Lock::Timeout=120 -o Acquire::Retries=3)

apt_get() {
    # 所有 apt 调用的唯一入口。
    # DEBIAN_FRONTEND=noninteractive：防止装包时弹出 tty 提问把脚本卡死。
    DEBIAN_FRONTEND=noninteractive apt-get "${APT_OPTS[@]}" "$@"
}

check_root() {
    if [[ "$EUID" -ne 0 ]]; then
        log "error" "需要 root 权限（用 sudo bash scripts/deploy.sh）"
        return 1
    fi
    log "ok" "root 权限"
    return 0
}


check_os() {    
    if [[ ! -r /etc/os-release ]]; then
        log "error" "读不到 /etc/os-release，无法确认系统"
        return 1
    fi
    # shellcheck disable=SC1091
    . /etc/os-release

    if [[ "${ID:-}" != "ubuntu" ]]; then
        log "error" "当前是 ${PRETTY_NAME:-未知系统}；本脚本只在 Ubuntu 上测过"
        return 1
    fi

    # 只看大版本：22.04 / 24.04 都放行，低于 22 的不放行
    local major="${VERSION_ID:-0}"
    major="${major%%.*}"
    if (( major < 22 )); then
        log "error" "Ubuntu ${VERSION_ID} 低于 22.04，没测过"
        return 1
    fi

    log "ok" "${PRETTY_NAME}"
    return 0
}

check_disk() {
    local avail_kb need_gb=5
    avail_kb="$(df -Pk / | awk 'NR==2 {print $4}')"

    if (( avail_kb < need_gb * 1024 * 1024 )); then
        log "error" "根分区只剩 $(( avail_kb / 1024 / 1024 )) GB，建议至少 ${need_gb} GB"
        return 1
    fi

    log "ok" "磁盘可用 $(( avail_kb / 1024 / 1024 )) GB"
    return 0
}

check_email() {
    # (sudo) EMAIL=you@example.com bash scripts/test.sh
    if [[ -z "${EMAIL:-}" ]]; then
        log "error" "请准备邮箱"
        return 1
    fi
    log "ok" "您的邮箱是$EMAIL，请留意消息"
    return 0
}

check_domain_dns() {
    # 无域名模式，跳过
    if [[ -z "${DOMAIN:-}" ]]; then
        return 0
    fi

    local resolved
    resolved="$(getent hosts "$DOMAIN" 2>/dev/null | awk '{print $1; exit}')"
    if [[ -z "$resolved" ]]; then
        log "error" "$DOMAIN 解析不出 IP —— 先去 DNS 加一条 A 记录指向本机"
        return 1
    fi

    # 查本机公网 IP（用第三方回显服务，可替换）
    local public_ip
    public_ip="$(curl -fsS --max-time 5 https://api.ipify.org 2>/dev/null || true)"
    if [[ -z "$public_ip" ]]; then
        log "warn" "$DOMAIN → ${resolved}（本机公网 IP 没查到，跳过比对）"
        return 0
    fi
    if [[ "$resolved" != "$public_ip" ]]; then
        log "error" "$DOMAIN 解析到 ${resolved}，本机公网 IP 是 ${public_ip} —— 对不上"
        return 1
    fi

    log "ok" "$DOMAIN → ${public_ip}"
    return 0
}

check_prerequisites() {
    local failed=0
    check_root       || failed=$((failed + 1))
    check_os         || failed=$((failed + 1))
    check_disk       || failed=$((failed + 1))
    check_email      || failed=$((failed + 1))
    check_domain_dns || failed=$((failed + 1))

    if (( failed > 0 )); then
        log "info" "体检发现 ${failed} 个阻塞问题，请处理后重试"
        return 1
    fi
    log "ok" "体检通过"
    return 0
}

# install_docker()  —— 实现见下方「装机器层」
# 初始状态：无docker/有docker、上次安装到一半退出
# 结束状态：docker compose 命令正常运行，
# 边界：保证幂等性，不管执行多少次最后状态要相同
# 失败：- 网络不通 | 提示用户检查网络
#       - 无源 | 尝试备用源
# 完成：log ok docker安装成功  

# ===========================================================================
# 装机器层：docker + compose v2
#
#   形状是"探测现在在哪 → 跑一串跑几遍结果一样的动作"。
#   只有两处分支：已经就绪就秒回；只差守护进程就不碰 apt。
#   其余状态共用同一条收敛流水线 —— 不为每个状态写一条专门路径，
#   否则就是替机器想象（见 doc/design/从零重建-设计讨论.md 第六节）。
#
#   判据是 docker compose（v2 插件，docker-compose-plugin 包）而不是 v1 的
#   docker-compose：docker-compose.yml 用了 `name:` 顶层键，ssl_renew.sh 也调的
#   是 `docker compose`，v1 认不了。
# ===========================================================================

# ---- 探测：只读、只吐词、不打日志 ------------------------------------------
#
# 为什么这几个函数一律不调用 log：它们的 stdout 会被 $(...) 捕获走，
# 混一条日志进去，状态字符串就被污染了。这就是设计文档第八节说的
# "数据走 stdout，成败走 return，两种东西走两个通道，混用必炸"。

docker_state() {
    # 只往 stdout 吐一个词，永远 return 0。
    # 为什么恒 return 0：探测到"没装 docker"不是错误，是正常状态。
    # 为什么这是唯一判据：这三条与 get_status.sh 的 check_docker 逐条对应、
    #   顺序相同。将来 check_docker 改成读这个词，从此只有一处实现
    #   （避免 infra-iac 那种"两处各写一套、永远不会一致"的病）。
    command -v docker >/dev/null 2>&1      || { echo "absent";         return 0; }
    docker compose version >/dev/null 2>&1 || { echo "cli-no-compose"; return 0; }
    docker info >/dev/null 2>&1            || { echo "daemon-down";    return 0; }
    echo "ready"
}

apt_state_ok() {
    # dpkg 是否一致（有没有"解包了但没配置"的包）。return 0 = 一致。
    local audit
    # `|| true` 是必须的：dpkg 万一返回非零，不能让它穿透 set -e 把脚本干掉。
    # 用 $() 而不是 `dpkg --audit | grep -q .`：管道里 grep 无匹配返回 1，
    # 配上 pipefail 会让"一切正常"反而失败。
    audit="$(dpkg --audit 2>/dev/null || true)"
    [[ -z "$audit" ]]
}

network_up() {
    # 判断"整个网络通不通"，不是"docker 源通不通"。
    # 靶子必须与 docker 源无关：不能拿备用源当探针，否则备用源自己挂了
    # 会被误判成"网络不通"，于是永远走不到回退那一步。
    # 只用 curl：它此时必然存在（ensure_base_tools 在前一步保证）。
    #   不要再叠一个 `getent hosts` —— 那只多一个依赖和一种误报：
    #   万一 getent 缺失而网络其实是通的，就会被错判成断网。
    curl -fsS --max-time 8 -o /dev/null https://archive.ubuntu.com/ubuntu/ || return 1
    return 0
}

ubuntu_codename() {
    # 只要 codename（jammy / noble），不把整个 os-release source 进全局 ——
    # 否则 ID / PRETTY_NAME 会泼到全局，和 check_os 里的撞车。
    # 优先 UBUNTU_CODENAME：它在 Ubuntu 上一定存在，且正是 apt 源要的那个词。
    local codename
    codename="$(. /etc/os-release && printf '%s\n' "${UBUNTU_CODENAME:-$VERSION_CODENAME}")"
    printf '%s\n' "$codename"
}

ubuntu_arch() {
    # 和 ubuntu_codename 对称：平台事实各有一个出处，写成一层薄包装。
    dpkg --print-architecture
}

provision_state() {
    # 一句话说清现在在哪。数据走 stdout，恒 return 0。
    # 顺序有讲究：先看 apt 一致性（它影响后面每一次 apt 操作），再看 docker 本体。
    if ! apt_state_ok; then
        echo "apt-broken"
        return 0
    fi

    # docker.list 已写、keyring 却不存在或是 0 字节 = 半装最典型的样子
    # （症状是 apt-get update 报 NO_PUBKEY）。-s 同时抓"文件在但是空的"。
    if [[ -f "$DOCKER_LIST" && ! -s "$DOCKER_KEYRING" ]]; then
        echo "repo-half"
        return 0
    fi

    docker_state
}

show_state() {
    # 只读探测。把每个状态判断的依据都打出来，方便对着看。
    echo "docker_state    = $(docker_state)"
    echo "apt_state_ok    = $(apt_state_ok && echo yes || echo no)"
    echo "network_up      = $(network_up && echo yes || echo no)"
    echo "provision_state = $(provision_state)"

    if command -v docker >/dev/null 2>&1; then
        echo "docker_version  = $(docker --version 2>/dev/null)"
        echo "compose_version = $(docker compose version --short 2>/dev/null || echo '（不可用）')"
    fi

    # 加 sudo 才有意义：非 root 跑 docker info 会因权限被拒，
    # 于是明明装好了也会被判成 daemon-down。
    if [[ "$EUID" -ne 0 ]]; then
        echo
        echo "提示：当前不是 root，docker 相关的判断可能不准（docker info 会被权限拒）"
    fi
}

choose_docker_repo() {
    # 选一个能用的 docker apt 源。返回数据（URL）走 stdout，只回退一次。
    # 候选放进数组、第一个活的胜出：将来要加第三个源不用改逻辑。
    local url codename
    codename="$(ubuntu_codename)"

    for url in "$DOCKER_REPO_PRIMARY" "$DOCKER_REPO_BACKUP"; do
        # 必须包在 if 里！裸 curl 失败会被 set -e 直接干掉脚本（本机实测），
        # 那样第二个候选根本没机会被试，回退链当场断掉。
        # 探针用 dists/<codename>/Release：一次同时验证三件事 ——
        #   域名可达、路径对、而且这个源确实有你这个发行版的仓库。
        #   codename 写错（源里没有该发行版）会自然被跳过，不留到 apt 才炸。
        if curl -fsS --max-time 10 -o /dev/null "${url}/dists/${codename}/Release"; then
            echo "$url"
            return 0
        fi
    done
    return 1
}

# ---- 收敛：跑几遍结果都一样 ------------------------------------------------

warn_if_apt_busy() {
    # 只说一声为什么可能卡住，不做任何修动作。
    # 不写 `systemctl stop apt-daily.timer`：那会悄悄推迟安全更新，
    # 是脚本不该替用户做的决定（要停的话写进文档，让用户自己决定）。
    # fuser 属于 psmisc，最小安装可能没有 —— 所以必须 command -v 兜底，
    # 不能让它变成硬依赖。
    if command -v fuser >/dev/null 2>&1 && fuser /var/lib/dpkg/lock-frontend >/dev/null 2>&1; then
        log "warn" "有别的 apt/dpkg 进程在跑（多半是 unattended-upgrades），排队等它结束…"
    fi
    return 0
}

ensure_apt_consistent() {
    # 修"上次装到一半"留下的 dpkg 半装状态。
    local audit
    audit="$(dpkg --audit 2>/dev/null || true)"
    if [[ -z "$audit" ]]; then
        return 0
    fi

    log "warn" "检测到上次安装中断（dpkg 有解包了但没配置的包），先修复"
    # 只 configure，不跑 `apt -f install`：后者会顺手升级/删除别的东西，
    # 对一个给人维护的脚本来说，副作用越小越好。
    DEBIAN_FRONTEND=noninteractive dpkg --configure -a
    log "ok" "dpkg 状态已修复"
    return 0
}

ensure_base_tools() {
    # 最小安装可能既没有 curl 也没有 ca-certificates，而下一步下 docker 公钥要用 curl。
    # 这一步只碰 Ubuntu 自己的源，还不需要 docker 源。
    local need=()
    command -v curl >/dev/null 2>&1 || need+=(curl)
    [[ -e /etc/ssl/certs/ca-certificates.crt ]] || need+=(ca-certificates)

    # 不能写成 `(( ${#need[@]} == 0 )) && return 0`。
    # 那样在数组非空（正是要补装的情形）时整条语句返回 1，set -e 会直接退出脚本。
    if (( ${#need[@]} == 0 )); then
        return 0
    fi

    log "info" "补装基础工具：${need[*]}"
    warn_if_apt_busy

    if ! apt_get update; then
        # 理论上这里有个环：要下 docker 公钥得先有 curl；要装 curl 得先能
        # apt-get update；而 apt-get update 会因为坏掉的 docker.list 整体失败。
        # 但这需要"curl 缺失"和"docker.list 损坏"同时发生，实际上凑不到一起
        # （docker.list 是下载过公钥才会有的，而那次下载就得有 curl）。
        # 所以不做"先把源挪开"那套，只在错误里给一条能自己查的线索。
        log "error" "apt-get update 失败，装不了 ${need[*]}"
        log "info"  "如果上面的错误提到 NO_PUBKEY 或 docker 源，检查这个文件：$DOCKER_LIST"
        return 1
    fi

    apt_get install -y "${need[@]}"
    return 0
}

ensure_docker_repo() {
    # 写 keyring 和 sources.list。两者都是"先比对再写"，所以可以反复跑。
    local url codename arch line tmp

    # ① 先判"是不是整个网络的问题" —— 是的话不浪费时间试备用源
    if ! network_up; then
        log "error" "网络不通：连 Ubuntu 官方源都访问不了"
        log "info"  "检查网络 / 云安全组出站规则 / DNS，然后重跑"
        return 1
    fi

    # ② 选源：主 → 备，只回退一次。
    #    这里的 `|| { ... }` 让 set -e 在赋值的这段挂起，所以失败不会直接杀掉脚本，
    #    而是走我们自己的报错分支。
    url="$(choose_docker_repo)" || {
        # 走到这里说明网络是通的，但两个源都取不到 = "源挂了/被墙"。
        # 这属于设计文档第六节里的"不可控"，归处是文档提示，不再多猜分支。
        log "error" "主源和备用源都取不到这个发行版的仓库"
        log "info"  "可以手动指定镜像后重跑，例如："
        log "info"  "  DOCKER_REPO_PRIMARY=https://<你的镜像>/linux/ubuntu sudo bash scripts/deploy.sh"
        return 1
    }
    if [[ "$url" != "$DOCKER_REPO_PRIMARY" ]]; then
        log "warn" "主源不可用，已回退到备用源：$url"
    fi

    codename="$(ubuntu_codename)"
    arch="$(ubuntu_arch)"

    # ③ 公钥：下到临时文件 → 和现有的比对 → 不一样才覆盖。
    #    为什么是"比对"而不是"文件存在就跳过"：一个被中断写出的 0 字节
    #    docker.asc 会被"存在即跳过"永远漏掉，而那正是这一层要修的病。
    #    用 .asc 装甲文本格式，可以免掉 gpg --dearmor，于是不需要 gnupg。
    tmp="$(mktemp)"
    if ! curl -fsSL --max-time 15 "${url}/gpg" -o "$tmp"; then
        log "error" "下载 docker 公钥失败：${url}/gpg"
        rm -f "$tmp"
        return 1
    fi
    # 目录从 DOCKER_KEYRING 推导，不另写一遍 /etc/apt/keyrings ——
    # 路径只留一个来源，避免"两处各写一套"。
    install -d -m 0755 "$(dirname "$DOCKER_KEYRING")"
    if [[ ! -f "$DOCKER_KEYRING" ]] || ! cmp -s "$tmp" "$DOCKER_KEYRING"; then
        install -m 0644 "$tmp" "$DOCKER_KEYRING"
        log "info" "已写入 docker 公钥：$DOCKER_KEYRING"
    fi
    rm -f "$tmp"

    # ④ apt 源行：同样先比对再写（内容一样就不动，免得白改 mtime）
    #    目录也先建：不假设 sources.list.d 一定在（和上面 keyrings 一样，路径从常量推导）
    install -d -m 0755 "$(dirname "$DOCKER_LIST")"
    line="deb [arch=${arch} signed-by=${DOCKER_KEYRING}] ${url} ${codename} stable"
    if [[ ! -f "$DOCKER_LIST" ]] || [[ "$(cat "$DOCKER_LIST")" != "$line" ]]; then
        printf '%s\n' "$line" > "$DOCKER_LIST"
        log "info" "已写入 apt 源：$DOCKER_LIST"
    fi

    return 0
}

ensure_docker_packages() {
    # apt-get install 天然幂等：已装且是最新就什么都不做。
    # 这就是这套设计敢下重手、不做前置判断的原因。
    warn_if_apt_busy
    apt_get update
    apt_get install -y "${DOCKER_PKGS[@]}"
    return 0
}

ensure_docker_daemon() {
    if [[ ! -d /run/systemd/system ]]; then
        # /run/systemd/system 存在 = systemd 是 PID 1，这是判断"能不能用 systemctl"
        # 的标准做法。
        log "warn" "这个环境没有 systemd（WSL1？容器？），没法 enable/start docker"
        log "info" "WSL 请用 WSL2，在 /etc/wsl.conf 里加 systemd=true 后 wsl --shutdown 重启"
        # 最后挣扎一下 SysV 兼容入口；失败也不算错，交给下面的轮询去判定。
        # 不在这里 `nohup dockerd &` 硬拉：那会让 docker 脱离 systemd 管辖，
        # 重启即失效，还留下没人管的进程。
        service docker start >/dev/null 2>&1 || true
    else
        # enable（开机自启）+ now（现在就起），一条命令两个语义，本身幂等
        systemctl enable --now docker
    fi

    # 轮询等守护进程就绪。为什么不能起完就往下走：containerd 要先起、
    # dockerd 要建 unix socket，这些都是异步的。
    local i
    for (( i = 0; i < 30; i++ )); do
        if docker info >/dev/null 2>&1; then
            log "ok" "docker 守护进程已就绪"
            return 0
        fi
        sleep 1
    done

    log "error" "等了 30 秒 docker 守护进程还没起来（用 systemctl status docker 看原因）"
    return 1
}

# ---- 验收 ----------------------------------------------------------------

verify_docker_layer() {
    # 本层的"结束状态" = docker compose 命令能正常运行。断言它，别观察它。
    # 两条命令都不发网络请求。故意不做 `docker run --rm hello-world`：
    #   它考的是"到 Docker Hub 的连通性"，那是第 4 层（起服务）的事；
    #   国内拉不动时会把一台装好的机器判成失败 —— 最坏的失败模式，
    #   会误导用户往错的方向修。
    if ! docker compose version >/dev/null 2>&1; then
        log "error" "断言失败：docker compose 还不能用"
        return 1
    fi
    if ! docker info >/dev/null 2>&1; then
        log "error" "断言失败：docker 守护进程没在跑"
        return 1
    fi

    local ver
    ver="$(docker compose version --short 2>/dev/null || true)"
    log "info" "docker compose ${ver:-就绪}"
    return 0
}

# ---- 本层入口 --------------------------------------------------------------

install_docker() {
    #   初始状态：无docker / 有docker / 上次安装到一半退出
    #   结束状态：docker compose 命令正常运行
    #   边界：保证幂等性，不管执行多少次最后状态要相同
    local state
    state="$(provision_state)"      # 数据走 stdout
    log "info" "进入状态：${state}"

    case "$state" in
        ready)
            # 已经就绪：一个 apt 都不碰。幂等最直接的体现 —— 重跑几乎零耗时。
            log "ok" "docker 已就绪，跳过安装"
            ;;
        daemon-down)
            # 包都在，只差把守护进程拉起来；省掉一次 apt-get update 的网络往返
            ensure_docker_daemon
            ;;
        *)
            # absent / cli-no-compose / apt-broken / repo-half 走同一条收敛流水线。
            # 每一步自己幂等，所以不需要为每个状态再写一条专门路径。
            ensure_apt_consistent
            ensure_base_tools
            ensure_docker_repo
            ensure_docker_packages
            ensure_docker_daemon
            ;;
    esac

    verify_docker_layer || return 1
    log "ok" "docker安装成功"
    return 0
}

layer_provision() {
    # 装机器层的入口。以后 ufw、建目录 作为兄弟函数加在这里。
    install_docker
}

# ---------------------------------------------------------------------------
# 主流程
# ---------------------------------------------------------------------------
main() {
    set -euo pipefail
    check_prerequisites
    layer_provision
}

# 被直接执行时才跑 main；被 source 进来时只加载函数，方便单独测某一层
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
