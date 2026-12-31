#!/usr/bin/env bash
xl_node_exists() { jq -e --arg id "xl-$2" '.inbounds[]|select(.tag==$id)' "$1/config.json" >/dev/null || xl_die "节点不存在：$2"; }
xl_vlessenc_pair() {
    local core=$1 method=$2 mask=${3:-native} output authentication decryption encryption
    case $method in
        none) printf '%s\n' '{"decryption":"none","encryption":"none"}'; return;;
        x25519) authentication=X25519;; mlkem768) authentication=ML-KEM-768;;
        *) xl_die 'VLESS Encryption 选项应为 none、x25519 或 mlkem768。';;
    esac
    output=$("$core" vlessenc 2>/dev/null) || xl_die '当前 Xray 核心不支持 xray vlessenc；请先更新核心。'
    decryption=$(awk -F '"' -v auth="$authentication" '/^Authentication: / {active=index($0,"Authentication: " auth ",")==1} active && /"decryption":/ {print $4; exit}' <<< "$output")
    encryption=$(awk -F '"' -v auth="$authentication" '/^Authentication: / {active=index($0,"Authentication: " auth ",")==1} active && /"encryption":/ {print $4; exit}' <<< "$output")
    jq -cn -L "$XL_APP/lib" --arg decryption "$decryption" --arg encryption "$encryption" --arg mask "$mask" '
      include "vlessenc"; {decryption:$decryption,encryption:$encryption} as $pair |
      if ($pair+{protocol:"vless"}|vless_pair_valid) then $pair|vless_pair_with_mask($mask)
      else error("无法从当前核心生成有效的 VLESS Encryption 密钥对") end' || xl_die '无法从当前核心生成 VLESS Encryption 密钥对。'
}
xl_validate_node_name() {
    jq -e '.name==null or (.name|type)=="string"' >/dev/null || xl_die '节点名称必须是字符串。'
}
xl_node_build() {
    local spec=$1 gen=$2 id=${3:-$(xl_id)} protocol net sec uuid password private short sni cert='' key='' cipher vless_enc mask pair unknown
    xl_validate_node_name <<< "$spec"
    if jq -e 'has("decryption") or has("encryption")' <<< "$spec" >/dev/null; then xl_die '请用 vless_enc 选择 none、mlkem768 或 x25519；Encryption 密钥由核心自动生成。'; fi
    if jq -e 'has("vless_enc_rotate")' <<< "$spec" >/dev/null; then xl_die 'vless_enc_rotate 仅用于修改已有节点。'; fi
    unknown=$(jq -r 'keys - ["name","public_address","public_port","port","listen","protocol","transport","security","uuid","password","username","flow","sni","path","host","mode","xmux","service_name","short_id","private_key","target","certificate","key_file","cipher","udp","up","down","obfs_password","hop_ports","vless_enc","vless_enc_mask"] | join("、")' <<< "$spec")
    [[ -z $unknown ]] || xl_die "未知创建字段：$unknown；结构配置请使用 xl config apply。"
    protocol=$(jq -r '.protocol // "vless"' <<< "$spec")
    [[ $protocol != hysteria2 ]] || { spec=$(jq '.protocol="hysteria"' <<< "$spec"); protocol=hysteria; }
    net=$(jq -r --arg p "$protocol" '.transport // (if $p=="hysteria" then "hysteria" else "tcp" end)' <<< "$spec")
    sec=$(jq -r --arg p "$protocol" '.security // (if $p=="shadowsocks" or $p=="socks" then "none" elif $p=="trojan" or $p=="hysteria" then "tls" else "reality" end)' <<< "$spec")
    spec=$(jq --arg protocol "$protocol" --arg transport "$net" --arg security "$sec" '.protocol=$protocol|.transport=$transport|.security=$security' <<< "$spec")
    if [[ $net != xhttp ]] && jq -e 'has("mode") or has("xmux")' <<< "$spec" >/dev/null; then xl_die 'mode 和 xmux 仅适用于 XHTTP。'; fi
    case "$protocol/$net/$sec" in
        vless/tcp/reality|vless/tcp/tls|vless/tcp/none|vless/ws/tls|vless/ws/none|vless/grpc/tls|vless/grpc/reality|vless/xhttp/tls|vless/xhttp/reality|trojan/tcp/tls|trojan/ws/tls|trojan/ws/none|trojan/grpc/tls|trojan/grpc/reality|trojan/xhttp/tls|trojan/xhttp/reality|hysteria/hysteria/tls|shadowsocks/tcp/none|socks/tcp/none) ;;
        *) xl_die "不支持的协议组合：$protocol/$net/$sec";;
    esac
    vless_enc=$(jq -r '.vless_enc // "none"' <<< "$spec")
    if [[ $protocol == vless ]]; then
        jq -e '.vless_enc==null or .vless_enc=="none" or .vless_enc=="x25519" or .vless_enc=="mlkem768"' <<< "$spec" >/dev/null || xl_die 'VLESS Encryption 选项应为 none、x25519 或 mlkem768。'
        if jq -e 'has("vless_enc_mask")' <<< "$spec" >/dev/null; then
            [[ $vless_enc != none ]] || xl_die '设置流量外观前需启用 VLESS Encryption。'
            jq -e '.vless_enc_mask=="native" or .vless_enc_mask=="xorpub" or .vless_enc_mask=="random"' <<< "$spec" >/dev/null || xl_die 'VLESS Encryption 流量外观应为 native、xorpub 或 random。'
        fi
        mask=$(jq -r '.vless_enc_mask // "native"' <<< "$spec")
        pair=$(xl_vlessenc_pair "$gen/core" "$vless_enc" "$mask")
        spec=$(jq --argjson pair "$pair" '.+$pair|del(.vless_enc,.vless_enc_mask)' <<< "$spec")
    elif jq -e 'has("vless_enc") or has("vless_enc_mask")' <<< "$spec" >/dev/null; then
        xl_die 'VLESS Encryption 参数仅适用于 VLESS。'
    fi
    xl_port "$(jq -r '.port // ""' <<< "$spec")" || xl_die '需要有效的监听端口。'
    sni=$(jq -r --arg sec "$sec" --arg default "$XL_DEFAULT_REALITY_SNI" '.sni // (if $sec=="reality" then $default else .public_address // $default end)' <<< "$spec")
    sni=${sni#[}; sni=${sni%]}
    xl_address "$sni" || xl_die 'SNI 格式无效。'
    uuid=$(jq -r '.uuid // ""' <<< "$spec"); [[ -n $uuid ]] || uuid=$("$gen/core" uuid)
    password=$(jq -r '.password // ""' <<< "$spec")
    cipher=$(jq -r '.cipher // "2022-blake3-aes-128-gcm"' <<< "$spec")
    if [[ $protocol == shadowsocks ]]; then
        case $cipher in aes-128-gcm|aes-256-gcm|chacha20-ietf-poly1305|xchacha20-ietf-poly1305|2022-blake3-aes-128-gcm|2022-blake3-aes-256-gcm|2022-blake3-chacha20-poly1305) ;; *) xl_die '不支持的 Shadowsocks 算法。';; esac
        if [[ -z $password ]]; then case $cipher in 2022-blake3-aes-128-gcm) password=$(openssl rand -base64 16);; 2022-*) password=$(openssl rand -base64 32);; *) password=$(openssl rand -hex 16);; esac; fi
    else [[ -n $password ]] || password=$(openssl rand -hex 16); fi
    private=$(jq -r '.private_key // ""' <<< "$spec"); short=$(openssl rand -hex 8)
    [[ $sec != reality || -n $private ]] || private=$("$gen/core" x25519 | awk '/^PrivateKey:/ {print $2}')
    if [[ $sec == tls ]]; then
        cert=$(jq -r '.certificate // ""' <<< "$spec"); key=$(jq -r '.key_file // ""' <<< "$spec")
        if [[ -z $cert && -z $key ]]; then mkdir -p "$gen/certs"; cert="$gen/certs/$id.pem"; key="$gen/certs/$id.key"; xl_cert_generate "$sni" "$cert" "$key"; fi
        [[ -n $cert && -n $key ]] || xl_die '证书和私钥必须同时提供。'
    fi
    jq -n -L "$XL_APP/lib" --argjson spec "$spec" --arg id "$id" --arg uuid "$uuid" --arg password "$password" --arg private "$private" --arg short "$short" --arg sni "$sni" --arg cert "$cert" --arg key "$key" -f "$XL_APP/lib/create.jq" > "$gen/node.tmp"
    if [[ $protocol == hysteria ]]; then xl_hy_options "$spec" "$gen/node.tmp"; fi
    xl_jq "$gen/config.json" --slurpfile node "$gen/node.tmp" '.inbounds += $node'
    xl_jq "$gen/meta.json" --arg id "$id" --argjson o "$spec" '
      .nodes[$id]={name:($o.name // (if $o.protocol=="hysteria" then "Hysteria2" else $id end))}
        + ($o|{public_address,public_port,encryption}|with_entries(select(.value!=null))) |
      if .nodes[$id].public_port then .nodes[$id].public_port|=tonumber else . end'
    rm -f "$gen/node.tmp"
    xl_note "节点 ID：$id"
}
xl_node_add_edit() { local spec=$1 gen=$2; xl_node_build "$spec" "$gen"; }
xl_batch_edit() {
    local file=$1 gen=$2 item
    jq -e 'type=="array" and length>0 and length<=128 and all(.[];type=="object")' "$file" >/dev/null || xl_die '批量文件应为 1..128 个节点对象的数组。'
    while IFS= read -r item; do xl_node_build "$item" "$gen"; done < <(jq -c '.[]' "$file")
}
xl_node_delete_edit() {
    local id=$1 gen=$2
    xl_node_exists "$gen" "$id"
    jq -e --arg id "$id" '.argo[$id]!=null' "$gen/meta.json" >/dev/null && xl_die '请先删除该节点的 Argo 隧道。'
    xl_jq "$gen/config.json" --arg tag "xl-$id" '.inbounds|=map(select(.tag!=$tag)) | .routing.rules|=map(select((.inboundTag // []|index($tag))==null))'
    xl_jq "$gen/meta.json" --arg id "$id" 'del(.nodes[$id])'
}
xl_node_update_edit() {
    # Change only requested fields in the live inbound; retain manual fields.
    local id=$1 patch=$2 gen=$3 protocol selection pair node invalid current rotate current_pair current_mask mask
    xl_node_exists "$gen" "$id"
    xl_validate_node_name <<< "$patch"
    if jq -e 'has("decryption") or has("encryption")' <<< "$patch" >/dev/null; then xl_die '请用 vless_enc 选择 none、mlkem768 或 x25519；Encryption 密钥由核心自动生成。'; fi
    jq -e 'keys - ["name","public_address","public_port","port","listen","uuid","password","username","flow","sni","path","host","mode","xmux","service_name","short_id","private_key","target","certificate","key_file","cipher","udp","up","down","obfs_password","hop_ports","vless_enc","vless_enc_rotate","vless_enc_mask"] | length==0' <<< "$patch" >/dev/null || xl_die '未知修改字段；结构修改请使用 xl config apply。'
    node=$(jq -c --arg tag "xl-$id" '.inbounds[]|select(.tag==$tag)' "$gen/config.json")
    protocol=$(jq -r .protocol <<< "$node")
    if jq -e 'has("vless_enc") or has("vless_enc_rotate") or has("vless_enc_mask")' <<< "$patch" >/dev/null; then
        [[ $protocol == vless ]] || xl_die 'VLESS Encryption 参数仅适用于 VLESS。'
        jq -e '.vless_enc==null or .vless_enc=="none" or .vless_enc=="x25519" or .vless_enc=="mlkem768"' <<< "$patch" >/dev/null || xl_die 'VLESS Encryption 选项应为 none、x25519 或 mlkem768。'
        jq -e '.vless_enc_rotate==null or .vless_enc_rotate==true or .vless_enc_rotate==false or .vless_enc_rotate=="true" or .vless_enc_rotate=="false"' <<< "$patch" >/dev/null || xl_die 'vless_enc_rotate 应为 true 或 false。'
        if jq -e 'has("vless_enc_mask")' <<< "$patch" >/dev/null; then
            jq -e '.vless_enc_mask=="native" or .vless_enc_mask=="xorpub" or .vless_enc_mask=="random"' <<< "$patch" >/dev/null || xl_die 'VLESS Encryption 流量外观应为 native、xorpub 或 random。'
        fi
        current_pair=$(jq -c --argjson node "$node" --arg id "$id" '{protocol:$node.protocol,decryption:($node.settings.decryption // "none"),encryption:(.nodes[$id].encryption // "none")}' "$gen/meta.json")
        current=$(jq -r -L "$XL_APP/lib" 'include "vlessenc"; vless_enc_mode' <<< "$current_pair")
        current_mask=$(jq -r -L "$XL_APP/lib" 'include "vlessenc"; vless_enc_mask' <<< "$current_pair")
        selection=$(jq -r --arg current "$current" '.vless_enc // $current' <<< "$patch")
        case $selection in none|x25519|mlkem768|custom) ;; *) xl_die 'Encryption 参数无效；请显式选择 none、x25519 或 mlkem768。';; esac
        rotate=$(jq -r '.vless_enc_rotate==true or .vless_enc_rotate=="true"' <<< "$patch")
        [[ $rotate != true || $selection != none ]] || xl_die '关闭 Encryption 时不能重新生成密钥。'
        if [[ $selection == none ]] && jq -e 'has("vless_enc_mask")' <<< "$patch" >/dev/null; then xl_die '设置流量外观前需启用 VLESS Encryption。'; fi
        mask=$(jq -r --arg current "$current_mask" '.vless_enc_mask // (if $current=="none" or $current=="invalid" then "native" else $current end)' <<< "$patch")
        if [[ $selection == "$current" && $rotate != true ]]; then
            if [[ $selection != none && $mask != "$current_mask" ]]; then
                pair=$(jq -c -L "$XL_APP/lib" --arg mask "$mask" 'include "vlessenc"; vless_pair_with_mask($mask)|{decryption,encryption}' <<< "$current_pair")
            else pair='{}'; fi
        else
            [[ $selection != custom ]] || xl_die '自定义认证组合不能自动换钥；请显式选择 x25519 或 mlkem768。'
            pair=$(xl_vlessenc_pair "$gen/core" "$selection" "$mask")
        fi
        patch=$(jq --argjson pair "$pair" '.+$pair|del(.vless_enc,.vless_enc_rotate,.vless_enc_mask)' <<< "$patch")
        if [[ $pair == '{}' ]]; then xl_note 'Encryption 设置未改变，保留现有密钥。'
        else xl_note 'Encryption 变更应用成功后，请重新导出并更新客户端配置。'; fi
    fi
    invalid=$(jq -nr -L "$XL_APP/lib" --argjson n "$node" --argjson p "$patch" '
      include "model";
      ($n.streamSettings.security // "none") as $sec |
      ($n|transport) as $net |
      ($p|keys[]) as $k |
      select(
        ($k=="uuid" and $n.protocol!="vless") or
        ($k=="password" and $n.protocol=="vless") or
        ($k=="username" and $n.protocol!="socks") or
        ($k=="flow" and $n.protocol!="vless") or
        ($k=="sni" and $sec!="tls" and $sec!="reality") or
        (($k=="path" or $k=="host") and (["ws","websocket","xhttp","splithttp"]|index($net)==null)) or
        ($k=="service_name" and $net!="grpc") or
        (($k=="mode" or $k=="xmux") and $net!="xhttp") or
        (($k=="certificate" or $k=="key_file") and $sec!="tls") or
        ($k=="cipher" and $n.protocol!="shadowsocks") or
        ($k=="udp" and $n.protocol!="socks") or
        (($k=="up" or $k=="down" or $k=="obfs_password" or $k=="hop_ports") and $n.protocol!="hysteria") or
        (($k=="target" or $k=="short_id" or $k=="private_key") and $sec!="reality") or
        (($k=="vless_enc" or $k=="decryption" or $k=="encryption") and $n.protocol!="vless")
      ) | $k')
    [[ -z $invalid ]] || xl_die "字段 $invalid 不适用于当前节点（$protocol）。"
    if jq -e 'has("target") or has("short_id") or has("private_key")' <<< "$patch" >/dev/null; then
        jq -e --arg tag "xl-$id" '.inbounds[]|select(.tag==$tag)|.streamSettings.security=="reality"' "$gen/config.json" >/dev/null || xl_die 'Reality target、Short ID 和私钥仅适用于已启用 REALITY 的节点。'
    fi
    if jq -e 'has("target")' <<< "$patch" >/dev/null; then
        jq -e '(.target|type)=="string" and (.target|length)>0' <<< "$patch" >/dev/null || xl_die 'Reality target 不能为空，应填写 host:port。'
    fi
    xl_jq "$gen/config.json" -L "$XL_APP/lib" --arg tag "xl-$id" --argjson p "$patch" '
      include "xhttp"; include "model";
      (.inbounds[]|select(.tag==$tag)) |= (
        if $p.port then .port=($p.port|tonumber) else . end |
        if $p.listen then .listen=$p.listen else . end |
        (if .protocol=="socks" then .settings|socks_account_key
         elif .settings.clients!=null then "clients" else "users" end) as $u |
        (if .streamSettings.xhttpSettings!=null then "xhttpSettings" elif .streamSettings.splithttpSettings!=null then "splithttpSettings" else "xhttpSettings" end) as $xkey |
        if $p.uuid then .settings[$u][0].id=$p.uuid else . end |
        if $p.flow!=null then .settings[$u][0].flow=$p.flow else . end |
        if $p.decryption!=null then .settings.decryption=$p.decryption else . end |
        if $p.password then
          if .protocol=="shadowsocks" then .settings.password=$p.password
          elif .protocol=="socks" then .settings[$u][0].pass=$p.password
          elif .protocol=="hysteria" then .settings[$u][0].auth=$p.password
          else .settings[$u][0].password=$p.password end else . end |
        if $p.username then .settings[$u][0].user=$p.username else . end |
        if $p.cipher then .settings.method=$p.cipher else . end |
        if $p.udp!=null then .settings.udp=($p.udp==true or $p.udp=="true") else . end |
        if $p.sni then if .streamSettings.security=="reality" then .streamSettings.realitySettings.serverNames[0]=$p.sni else .streamSettings.tlsSettings.serverName=$p.sni end else . end |
        if $p.path then if ((.streamSettings.method // .streamSettings.network) as $net | ["ws","websocket"]|index($net)!=null) then .streamSettings.wsSettings.path=$p.path else .streamSettings[$xkey].path=$p.path end else . end |
        if $p.host then if ((.streamSettings.method // .streamSettings.network) as $net | ["ws","websocket"]|index($net)!=null) then .streamSettings.wsSettings.host=$p.host else .streamSettings[$xkey].host=$p.host end else . end |
        if $p.service_name then .streamSettings.grpcSettings.serviceName=$p.service_name else . end |
        if ($p|has("mode") or has("xmux")) then .streamSettings[$xkey] |= with_xhttp_options($p) else . end |
        if $p.short_id!=null then .streamSettings.realitySettings.shortIds[0]=$p.short_id else . end |
        if $p.private_key then .streamSettings.realitySettings.privateKey=$p.private_key else . end |
        if $p.target then .streamSettings.realitySettings|=(del(.dest)|.target=$p.target) else . end |
        if $p.certificate then .streamSettings.tlsSettings.certificates[0].certificateFile=$p.certificate else . end |
        if $p.key_file then .streamSettings.tlsSettings.certificates[0].keyFile=$p.key_file else . end )'
    xl_jq "$gen/meta.json" --arg id "$id" --argjson p "$patch" '.nodes[$id] += ($p|with_entries(select(.key=="name" or .key=="public_address" or .key=="public_port" or .key=="encryption"))) | if .nodes[$id].public_port then .nodes[$id].public_port|=tonumber else . end'
    if jq -e 'has("up") or has("down") or has("obfs_password") or has("hop_ports")' <<< "$patch" >/dev/null; then
        jq --arg tag "xl-$id" '.inbounds[]|select(.tag==$tag)' "$gen/config.json" > "$gen/node.tmp"
        xl_hy_options "$patch" "$gen/node.tmp"
        xl_jq "$gen/config.json" --arg tag "xl-$id" --slurpfile node "$gen/node.tmp" '(.inbounds[]|select(.tag==$tag))=$node[0]'
        rm -f "$gen/node.tmp"
    fi
}
xl_node_list() {
    jq -r --slurpfile m "$XL_GEN/meta.json" '.inbounds[]|select(.tag|startswith("xl-"))|(.tag|ltrimstr("xl-")) as $id|[$id,($m[0].nodes[$id].name // $id),.protocol,(.port|tostring)]|@tsv' "$XL_GEN/config.json"
}
xl_nat_edit() {
    local file=$1 gen=$2
    jq -e 'type=="object" and (.enabled|type)=="boolean" and (.address|type)=="string" and (.mappings|type)=="array" and all(.mappings[];(.protocol=="tcp" or .protocol=="udp") and (.local|type)=="number" and (.public|type)=="number" and .local>=1 and .local<=65535 and .public>=1 and .public<=65535 and .local==(.local|floor) and .public==(.public|floor)) and ([.mappings[]|[.protocol,.local]]|length==(unique|length)) and ([.mappings[]|[.protocol,.public]]|length==(unique|length))' "$file" >/dev/null || xl_die 'NAT 声明无效或存在重复映射。'
    xl_jq "$gen/meta.json" --slurpfile nat "$file" '.nat=$nat[0]'
}
xl_validate_endpoints() {
    local gen=$1 bindings row port proto hex old public='[]' snapshot
    bindings=$(jq -c -L "$XL_APP/lib" --slurpfile m "$gen/meta.json" 'include "model"; [.inbounds[] | . as $i | (.port|ports)[] as $p | ($i|wire)[] as $w | {port:$p,wire:$w}]+[$m[0].forwards[]|select(.engine=="nftables")|.port as $p|(.protocol|split(","))[]|{port:$p,wire:.}]' "$gen/config.json")
    jq -e 'all(.[];.port>=1 and .port<=65535 and .port==(.port|floor)) and (length==(unique|length))' <<< "$bindings" >/dev/null || xl_die '监听端口重复或无效。'
    local id
    while IFS= read -r id; do
        jq -e -L "$XL_APP/lib" --slurpfile m "$gen/meta.json" --arg id "$id" 'include "model"; snapshot($m[0];$id)|.server|length>0' "$gen/config.json" >/dev/null || xl_die "节点 $id 缺少公网地址或映射。"
        snapshot=$(jq -c -L "$XL_APP/lib" --slurpfile m "$gen/meta.json" --arg id "$id" 'include "model"; snapshot($m[0];$id)' "$gen/config.json")
        public=$(jq -cn --argjson old "$public" --argjson s "$snapshot" '$old + [$s.public_ports[] as $p | ($s.inbound|if .protocol=="hysteria" then ["udp"] elif .protocol=="shadowsocks" or (.protocol=="socks" and .settings.udp) then ["tcp","udp"] else ["tcp"] end)[] | {server:$s.server,port:$p,wire:.}]')
    done < <(jq -r '.nodes|keys[]' "$gen/meta.json")
    jq -e 'all(.[];.port>=1 and .port<=65535 and .port==(.port|floor)) and (length==(unique|length))' <<< "$public" >/dev/null || xl_die '公网端口无效或节点公网端点重复。'
    jq -e '.nodes|all(.[]; ((.public_address // "")|test("^[^ /@#?\t\r\n]*$")))' "$gen/meta.json" >/dev/null || xl_die '公网地址格式无效。'
    old=$(xl_current)
    while IFS= read -r row; do
        port=$(jq -r .port <<< "$row"); proto=$(jq -r .wire <<< "$row")
        if xl_service_alive && jq -e -L "$XL_APP/lib" --argjson p "$port" --arg w "$proto" 'include "model"; any(.inbounds[];((.port|ports|index($p))!=null) and ((wire|index($w))!=null))' "$old/config.json" >/dev/null; then continue; fi
        printf -v hex '%04X' "$port"
        if awk -v p="$hex" -v proto="$proto" 'FNR>1 {split($2,a,":"); if(a[2]==p && (proto=="udp" || $4=="0A")) found=1} END {exit !found}' "/proc/net/$proto" "/proc/net/${proto}6" 2>/dev/null; then xl_die "$proto 端口 $port 已被占用。"; fi
    done < <(jq -c '.[]' <<< "$bindings")
}
xl_config_edit() {
    local file=$1 gen=$2
    xl_validate_json "$file"; cp "$file" "$gen/config.json"
    xl_core_migrate_config "$gen" "$(xl_installed_core_version "$gen/core")"
}
xl_dns_edit() { local file=$1 gen=$2; xl_validate_json "$file"; xl_jq "$gen/config.json" --slurpfile dns "$file" '.dns=$dns[0]'; }
