#!/usr/bin/env bash
xl_installed_core_version() {
    local binary=${1:-"$XL_STATE/current/core"} output
    [[ -x $binary ]] || { printf '未安装'; return 0; }
    if ! output=$("$binary" version 2>/dev/null); then printf '未知'; return 0; fi
    output=${output%%$'\n'*}
    [[ $output == Xray\ * ]] || { printf '未知'; return 0; }
    output=${output#Xray }
    printf '%s' "${output%% *}"
}
xl_menu_header() {
    local version core_version status count=0 init
    version=$(cat "$XL_APP/VERSION"); core_version=$(xl_installed_core_version); init=$(xl_init_system)
    status='尚未安装'
    if [[ -f $XL_STATE/current/config.json ]]; then
        count=$(jq '.inbounds|map(select(.tag|startswith("xl-")))|length' "$XL_STATE/current/config.json")
        status='已停止'; if xl_service_alive; then status='运行中'; fi
    fi
    if [[ -t 1 && ${TERM:-dumb} != dumb && -z ${NO_COLOR:-} ]]; then printf '\033[1;36m'; fi
    printf '\n════════════════════════════════════════════════\n'
    printf '  xray-lite v%s · Xray-core：%s\n' "$version" "$core_version"
    printf '  Haikure/xray-lite\n'
    printf '  服务：%s  节点：%s  模式：%s\n' "$status" "$count" "$init"
    printf '════════════════════════════════════════════════\n'
    if [[ -t 1 && ${TERM:-dumb} != dumb && -z ${NO_COLOR:-} ]]; then printf '\033[0m'; fi
    cat <<'EOF'
  节点管理
   1 添加节点       2 Argo 隧道      3 查看节点
   4 删除节点       5 修改节点      20 批量创建
  服务管理
   6 重启服务       7 停止服务       8 运行状态
   9 实时日志      10 定时重启      22 启动服务
  配置与维护
  11 DNS/时间诊断  12 配置检查      13 脚本更新
  14 DNS 设置      15 核心更新      16 NAT 设置
  17 卸载          23 回滚
  进阶功能
  18 中转/导入     19 端口转发      21 批量 YAML

   0 退出
EOF
}
xl_prompt_secret() {
    local _secret_label=$1 _secret_target=$2
    if [[ -t 0 ]]; then
        IFS= read -r -s -p "$_secret_label：" "$_secret_target" || return 1
        printf '\n' >&2
    else IFS= read -r "$_secret_target" || return 1; fi
}
xl_menu_file_command() (
    # JSON and passwords travel through a private file, not command arguments.
    local json=$1; shift
    local file; file=$(mktemp)
    trap 'rm -f -- "$file"' EXIT
    printf '%s\n' "$json" > "$file"
    bash "$XL_APP/xl" "$@" --file "$file"
)
xl_pick_node() {
    local _pick_target=$1 _pick_rows _pick_selection _pick_id _pick_index=0 _pick_label _pick_protocol _pick_port
    _pick_rows=$(xl_read xl_node_list) || return 1
    [[ -n $_pick_rows ]] || { xl_note '暂无节点，请先添加。'; return 1; }
    local -a _pick_ids=()
    while IFS=$'\t' read -r _pick_id _pick_label _pick_protocol _pick_port; do
        _pick_ids+=("$_pick_id"); _pick_index=$((_pick_index+1))
        printf '%2s) %s · %s · %s\n' "$_pick_index" "$_pick_label" "$_pick_protocol" "$_pick_port" >&2
    done <<< "$_pick_rows"
    xl_prompt '节点序号（0 返回，也可输入节点 ID）' _pick_selection 0 || return 1
    [[ $_pick_selection != 0 ]] || return 1
    if [[ $_pick_selection =~ ^[0-9]+$ ]]; then
        (( 10#$_pick_selection >= 1 && 10#$_pick_selection <= ${#_pick_ids[@]} )) || { xl_note '节点序号无效。'; return 1; }
        printf -v "$_pick_target" '%s' "${_pick_ids[10#$_pick_selection-1]}"
    else printf -v "$_pick_target" '%s' "$_pick_selection"; fi
}
xl_vless_enc_label() {
    case $1 in
        none) printf '关闭';; mlkem768) printf 'ML-KEM-768（后量子认证）';; x25519) printf 'X25519';;
        custom) printf '自定义认证组合';; *) printf '参数不完整或格式无效';;
    esac
}
xl_pick_vless_enc() {
    local _enc_target=$1 _enc_default=${2:-0} _enc_choice _enc_mode _enc_keep=0
    printf '%s\n' 'VLESS Encryption：' '   0 关闭' '   1 ML-KEM-768（后量子认证）' '   2 X25519'
    if [[ $_enc_default == keep ]]; then _enc_keep=1; _enc_default=3; printf '%s\n' '   3 保持当前'; fi
    while :; do
        xl_prompt 选择 _enc_choice "$_enc_default" || return 1
        case $_enc_choice in
            0) _enc_mode=none;; 1) _enc_mode=mlkem768;; 2) _enc_mode=x25519;;
            3) if (( _enc_keep )); then _enc_mode=keep; else xl_note 'VLESS Encryption 选项无效。'; continue; fi;;
            *) xl_note 'VLESS Encryption 选项无效。'; continue;;
        esac
        printf -v "$_enc_target" '%s' "$_enc_mode"
        return 0
    done
}
xl_pick_vless_enc_mask() {
    local _mask_target=$1 _mask_default=${2:-native} _mask_choice _mask_value _mask_keep=0
    printf '%s\n' 'Encryption 流量外观：' '   0 native（原始格式）' '   1 xorpub（混淆公钥）' '   2 random（全随机，不支持 Splice 加速）'
    case $_mask_default in
        native) _mask_default=0;; xorpub) _mask_default=1;; random) _mask_default=2;;
        keep) _mask_keep=1; _mask_default=3; printf '%s\n' '   3 保持当前';;
    esac
    while :; do
        xl_prompt 选择 _mask_choice "$_mask_default" || return 1
        case $_mask_choice in
            0) _mask_value=native;; 1) _mask_value=xorpub;; 2) _mask_value=random;;
            3) if (( _mask_keep )); then _mask_value=keep; else xl_note 'Encryption 流量外观选项无效。'; continue; fi;;
            *) xl_note 'Encryption 流量外观选项无效。'; continue;;
        esac
        printf -v "$_mask_target" '%s' "$_mask_value"
        return 0
    done
}
xl_vless_flow_supported() {
    local protocol=$1 transport=$2 security=$3 encryption=${4:-none}
    [[ $protocol == vless ]] && [[ $encryption != none || ( $transport == tcp && ( $security == tls || $security == reality ) ) ]]
}
xl_pick_vless_flow() {
    local _flow_target=$1 _flow_default=${2:-none} _flow_choice _flow_value _flow_keep=0
    printf '%s\n' 'VLESS flow：' '   0 关闭' '   1 Vision（xtls-rprx-vision）'
    if [[ $_flow_default == keep ]]; then
        _flow_keep=1; _flow_default=2
        printf '%s\n' '   2 保持当前'
    else
        [[ $_flow_default != vision ]] || _flow_default=1
        [[ $_flow_default != none ]] || _flow_default=0
    fi
    while :; do
        xl_prompt 选择 _flow_choice "$_flow_default" || return 1
        case $_flow_choice in
            0) _flow_value='';;
            1) _flow_value=xtls-rprx-vision;;
            2) if (( _flow_keep )); then _flow_value=keep; else xl_note 'VLESS flow 选项无效。'; continue; fi;;
            *) xl_note 'VLESS flow 选项无效。'; continue;;
        esac
        printf -v "$_flow_target" '%s' "$_flow_value"
        return 0
    done
}
xl_reality_target_host() {
    local _target_host=$1
    if [[ $_target_host == \[*\]* ]]; then
        _target_host=${_target_host#\[}; _target_host=${_target_host%%\]*}
    elif [[ $_target_host =~ ^[^:]+:[0-9]+$ ]]; then
        _target_host=${_target_host%:*}
    fi
    printf '%s\n' "$_target_host"
}
xl_prompt_xmux() {
    local _output=$1 _current=$2 _mux='{}' _key _value _default _label
    xl_note '范围可填 8 或 8-16。并发流数和连接数择一启用，输入 - 恢复核心默认。'
    for _key in maxConcurrency maxConnections cMaxReuseTimes hMaxRequestTimes hMaxReusableSecs hKeepAlivePeriod; do
        _default=$(jq -r --arg k "$_key" '.[$k] // "-"' <<< "$_current")
        case $_key in
            maxConcurrency) _label='每条连接的并发流数';; maxConnections) _label='连接数';;
            cMaxReuseTimes) _label='连接复用次数';; hMaxRequestTimes) _label='HTTP 请求次数';;
            hMaxReusableSecs) _label='可复用秒数';; hKeepAlivePeriod) _label='保活间隔（整数秒）';;
        esac
        xl_prompt "$_label $_key" _value "$_default" || return 1
        [[ $_value != - ]] || continue
        _mux=$(jq -c --arg k "$_key" --arg v "$_value" '.[$k]=(if $k=="hKeepAlivePeriod" then $v|tonumber else $v end)' <<< "$_mux") || return 1
    done
    printf -v "$_output" '%s' "$_mux"
}
xl_xhttp_export_interactive() {
    local id=$1 model format mode mux
    model=$(xl_read xl_node_edit_snapshot "$id") || return 1
    [[ $(jq -r .transport <<< "$model") == xhttp ]] || return 0
    xl_prompt '自定义本次 XHTTP 导出（link / xray / yaml，回车返回）' format || return 0
    case $format in '') return 0;; link|xray|yaml) ;; *) xl_note '格式无效。'; return 1;; esac
    xl_prompt 'XHTTP 模式 auto / packet-up / stream-up / stream-one' mode "$(jq -r '.xhttp.mode // "auto"' <<< "$model")" || return 0
    xl_prompt_xmux mux "$(jq -c -L "$XL_APP/lib" 'include "xhttp"; .xhttp|xhttp_extra|.xmux // {}' <<< "$model")" || return 0
    xl_read xl_export "$id" "$format" --mode "$mode" --xmux "$mux"
}
xl_node_edit_interactive() {
    local id=${1:-} choice field value patch model protocol transport security vless_enc mask flow flow_default sync target_host
    [[ -n $id ]] || xl_pick_node id || return 0
    while :; do
        model=$(xl_read xl_node_edit_snapshot "$id") || return 1
        protocol=$(jq -r .protocol <<< "$model"); transport=$(jq -r .transport <<< "$model"); security=$(jq -r .security <<< "$model")
        vless_enc=$(jq -r .vless_enc <<< "$model"); flow=$(jq -r .flow <<< "$model")
        mask=$(jq -r '.vless_enc_mask // "none"' <<< "$model")
        if [[ $protocol == hysteria && $transport == hysteria ]]; then
            printf '\n修改：%s · Hysteria2 / %s\n' "$(jq -r .name <<< "$model")" "${security^^}"
        else
            printf '\n修改：%s · %s / %s / %s\n' "$(jq -r .name <<< "$model")" "$protocol" "$transport" "$security"
        fi
        if [[ $security == reality ]]; then printf '当前 Reality target：%s\n' "$(jq -r '.target // "未设置"' <<< "$model")"; fi
        if [[ $protocol == vless ]]; then printf '当前 Encryption：%s · 外观：%s · flow：%s\n' "$(xl_vless_enc_label "$vless_enc")" "$mask" "${flow:-未启用}"; fi
        printf '%s\n' '   1 名称                2 公网地址            3 监听端口            4 公网端口'
        if [[ $protocol == vless ]]; then printf '%s\n' '   5 UUID'; else printf '%s\n' '   6 密码'; fi
        if [[ $protocol == socks ]]; then printf '%s\n' '   7 SOCKS用户名        17 SOCKS UDP'; fi
        if [[ $security == tls || $security == reality ]]; then printf '%s\n' '   8 SNI'; fi
        case $transport in
            ws|xhttp) printf '%s\n' '   9 传输路径           10 Host';;
            grpc) printf '%s\n' '  11 gRPC服务名';;
        esac
        if [[ $transport == xhttp ]]; then printf '  27 XHTTP 模式（%s）   28 XMUX 复用参数\n' "$(jq -r '.xhttp.mode // "auto"' <<< "$model")"; fi
        if [[ $security == tls ]]; then printf '%s\n' '  12 证书和私钥'; fi
        if [[ $security == reality ]]; then printf '%s\n' '  13 Reality目标        14 Short ID           15 Reality私钥'; fi
        if [[ $protocol == shadowsocks ]]; then printf '%s\n' '  16 SS算法'; fi
        if [[ $protocol == hysteria ]]; then printf '%s\n' '  18 HY2上传Mbps        19 HY2下载Mbps        20 Salamander         21 HY2跳跃端口'; fi
        printf '%s\n' '  22 JSON文件            0 返回'
        if [[ $protocol == vless ]]; then
            printf '%s\n' '  23 VLESS Encryption'
            if xl_vless_flow_supported "$protocol" "$transport" "$security" "$vless_enc"; then printf '%s\n' '  24 VLESS flow'; fi
            if [[ $vless_enc == mlkem768 || $vless_enc == x25519 ]]; then printf '%s\n' '  25 重新生成 Encryption 密钥（旧链接失效）'; fi
            if [[ $mask == native || $mask == xorpub || $mask == random ]]; then printf '%s\n' '  26 Encryption 流量外观'; fi
        fi
        xl_prompt 选择 choice 0 || return 0
        case $choice in
            0) return 0;;
            1) field=name;; 2) field=public_address;; 3) field=port;; 4) field=public_port;;
            5) field=uuid;; 6) field=password;; 7) field=username;; 8) field=sni;;
            9) field=path;; 10) field=host;; 11) field=service_name;;
            12) local cert key; xl_prompt '完整证书链绝对路径' cert || return 0; xl_prompt '私钥绝对路径' key || return 0; bash "$XL_APP/xl" cert "$id" "$cert" "$key" || true; continue;;
            13)
                [[ $security == reality ]] || { xl_note '当前节点未启用 REALITY。'; continue; }
                xl_prompt 'Reality target（域名或 IP:端口）' value || return 0
                if [[ $transport == xhttp ]]; then xl_prompt '同步 SNI 和 XHTTP Host？y/N' sync n || return 0
                else xl_prompt '同步 SNI？y/N' sync n || return 0; fi
                patch=$(jq -cn --arg target "$value" '{target:$target}')
                case $sync in
                    y|Y|yes|YES)
                        target_host=$(xl_reality_target_host "$value")
                        patch=$(jq -cn --arg target "$value" --arg host "$target_host" --arg transport "$transport" '{target:$target,sni:$host} + (if $transport=="xhttp" then {host:$host} else {} end)')
                        ;;
                esac
                xl_menu_file_command "$patch" node set "$id" || true
                continue;;
            14) [[ $security == reality ]] || { xl_note '当前节点未启用 REALITY。'; continue; }; field=short_id;;
            15) [[ $security == reality ]] || { xl_note '当前节点未启用 REALITY。'; continue; }; field=private_key;; 16) field=cipher;;
            17) field=udp;; 18) field=up;; 19) field=down;; 20) field=obfs_password;; 21) field=hop_ports;;
            22) xl_prompt '修改 JSON 文件' value || return 0; bash "$XL_APP/xl" node set "$id" --file "$value" || true; continue;;
            23)
                [[ $protocol == vless ]] || { xl_note '仅 VLESS 节点支持此选项。'; continue; }
                xl_pick_vless_enc value keep || return 0
                [[ $value != keep ]] || continue
                if [[ $value == "$vless_enc" ]]; then xl_note 'Encryption 模式未改变，保留现有密钥。'; continue; fi
                patch=$(jq -cn --arg value "$value" '{vless_enc:$value}')
                xl_menu_file_command "$patch" node set "$id" || true
                continue;;
            24)
                xl_vless_flow_supported "$protocol" "$transport" "$security" "$vless_enc" || { xl_note '当前 VLESS 组合不支持此 flow 选项。'; continue; }
                flow_default=none
                [[ $flow != xtls-rprx-vision ]] || flow_default=vision
                xl_pick_vless_flow value keep || return 0
                [[ $value != keep ]] || continue
                [[ $value != "$flow" ]] || { xl_note 'VLESS flow 未改变。'; continue; }
                patch=$(jq -cn --arg flow "$value" '{flow:$flow}')
                xl_menu_file_command "$patch" node set "$id" || true
                continue;;
            25)
                [[ $protocol == vless && ( $vless_enc == mlkem768 || $vless_enc == x25519 ) ]] || { xl_note '请先选择并启用 VLESS Encryption 模式。'; continue; }
                patch=$(jq -cn --arg mode "$vless_enc" '{vless_enc:$mode,vless_enc_rotate:true}')
                xl_menu_file_command "$patch" node set "$id" || true
                continue;;
            26)
                [[ $protocol == vless && ( $mask == native || $mask == xorpub || $mask == random ) ]] || { xl_note '请先启用有效的 VLESS Encryption。'; continue; }
                xl_pick_vless_enc_mask value keep || return 0
                [[ $value != keep ]] || continue
                [[ $value != "$mask" ]] || { xl_note 'Encryption 流量外观未改变。'; continue; }
                patch=$(jq -cn --arg value "$value" '{vless_enc_mask:$value}')
                xl_menu_file_command "$patch" node set "$id" || true
                continue;;
            27|28)
                [[ $transport == xhttp ]] || { xl_note '此选项仅适用于 XHTTP。'; continue; }
                if [[ $choice == 27 ]]; then
                    xl_prompt 'XHTTP 模式 auto / packet-up / stream-up / stream-one' value "$(jq -r '.xhttp.mode // "auto"' <<< "$model")" || return 0
                    patch=$(jq -cn --arg mode "$value" '{mode:$mode}')
                else
                    xl_prompt_xmux value "$(jq -c -L "$XL_APP/lib" 'include "xhttp"; .xhttp|xhttp_extra|.xmux // {}' <<< "$model")" || return 0
                    patch=$(jq -cn --argjson mux "$value" '{xmux:$mux}')
                fi
                xl_menu_file_command "$patch" node set "$id" || true
                continue;;
            *) xl_note '选择无效。'; continue;;
        esac
        case $field in
            password|private_key|obfs_password) xl_prompt_secret '新值（输入隐藏）' value || return 0;;
            *) xl_prompt "新值 $field" value || return 0;;
        esac
        patch=$(jq -cn --arg key "$field" --arg value "$value" '{($key):$value}')
        xl_menu_file_command "$patch" node set "$id" || true
    done
}
xl_forward_interactive() {
    local choice id port target target_port protocol engine spec
    cat <<'EOF'
   1 添加/修改规则             2 查看规则
   3 删除规则                  4 切换引擎
   0 返回
EOF
    xl_prompt 选择 choice 0 || return 0
    case $choice in
        0) return;; 2) bash "$XL_APP/xl" forward list; return;;
        3) xl_prompt 规则ID id || return 0; bash "$XL_APP/xl" forward delete "$id"; return;;
        4) xl_prompt 规则ID id || return 0; xl_prompt '引擎 xray/nftables' engine xray || return 0; bash "$XL_APP/xl" forward engine "$id" "$engine"; return;;
        1) ;; *) xl_note '选择无效。'; return 1;;
    esac
    xl_prompt 规则ID id || return 0
    xl_prompt 监听端口 port 20001 || return 0
    xl_prompt 目标IP或域名 target || return 0
    xl_prompt 目标端口 target_port 443 || return 0
    xl_prompt '协议 tcp/udp/tcp,udp' protocol tcp || return 0
    xl_prompt '引擎 xray/nftables' engine xray || return 0
    spec=$(jq -cn --arg port "$port" --arg target "$target" --arg tp "$target_port" --arg protocol "$protocol" --arg engine "$engine" '{port:$port,target:$target,target_port:$tp,protocol:$protocol,engine:$engine}')
    xl_menu_file_command "$spec" forward set "$id"
}
xl_dns_interactive() (
    local servers file
    xl_prompt 'DNS 地址（逗号分隔）' servers '1.1.1.1,8.8.8.8,localhost' || return 0
    file=$(mktemp); trap 'rm -f -- "$file"' EXIT
    jq -n --arg servers "$servers" '{servers:($servers|split(",")|map(gsub("^ +| +$";"")|select(length>0))),queryStrategy:"UseIP"}' > "$file"
    bash "$XL_APP/xl" dns "$file"
)
xl_nat_interactive() (
    local choice address mappings='[]' local_port public_port protocol file
    printf '%s\n' '' '   1 配置 NAT 映射             2 查看当前声明' '   3 关闭 NAT 模式             0 返回'
    xl_prompt 选择 choice 0 || return 0
    case $choice in 0) return;; 2) bash "$XL_APP/xl" nat show; return;; 1|3) ;; *) xl_note '选择无效。'; return 1;; esac
    file=$(mktemp); trap 'rm -f -- "$file"' EXIT
    if [[ $choice == 3 ]]; then printf '%s\n' '{"enabled":false,"address":"","mappings":[]}' > "$file"
    else
        xl_note '请输入全部映射；保存后替换现有 NAT 声明。每个跳跃端口需逐项声明。'
        xl_prompt 公网IP或域名 address || return 0
        while :; do
            xl_prompt '容器监听端口（0 完成）' local_port 0 || return 0
            [[ $local_port != 0 ]] || break
            xl_prompt 公网端口 public_port "$local_port" || return 0
            xl_prompt '协议 tcp/udp/tcp,udp' protocol tcp || return 0
            xl_port "$local_port" && xl_port "$public_port" || { xl_note '端口无效。'; continue; }
            [[ $protocol == tcp || $protocol == udp || $protocol == tcp,udp ]] || { xl_note '协议无效。'; continue; }
            mappings=$(jq -cn --argjson old "$mappings" --argjson local "$local_port" --argjson public "$public_port" --arg protocol "$protocol" '$old + [$protocol|split(",")[]|{local:$local,public:$public,protocol:.}]')
        done
        jq -n --arg address "$address" --argjson mappings "$mappings" '{enabled:true,address:$address,mappings:$mappings}' > "$file"
    fi
    bash "$XL_APP/xl" nat set "$file"
)
xl_argo_interactive() {
    local choice id kind hostname tunnel credentials spec
    printf '%s\n' '' '   1 安装/更新 cloudflared     2 添加隧道' '   3 查看隧道                  4 删除隧道' '   0 返回'
    xl_prompt 选择 choice 0 || return 0
    case $choice in 0) return;; 1) bash "$XL_APP/xl" argo install; return;; 3) bash "$XL_APP/xl" argo list; return;; 2|4) ;; *) xl_note '选择无效。'; return 1;; esac
    xl_pick_node id || return 0
    if [[ $choice == 4 ]]; then bash "$XL_APP/xl" argo delete "$id"; return; fi
    xl_prompt '类型 quick（临时）/fixed（固定）' kind quick || return 0
    spec=$(jq -cn --arg kind "$kind" '{kind:$kind}')
    if [[ $kind == fixed ]]; then
        xl_prompt 公网域名 hostname || return 0
        xl_prompt 隧道UUID tunnel || return 0
        xl_prompt 凭据JSON绝对路径 credentials || return 0
        spec=$(jq -cn --arg kind "$kind" --arg hostname "$hostname" --arg tunnel "$tunnel" --arg credentials "$credentials" '{kind:$kind,hostname:$hostname,tunnel_id:$tunnel,credentials:$credentials}')
    fi
    xl_menu_file_command "$spec" argo add "$id"
}
