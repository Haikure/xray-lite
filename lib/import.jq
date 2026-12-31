# Parse third-party URIs without eval or external interpreters.
# Decode a run of %HH bytes as UTF-8, including on jq versions without @urid.
def decode_percent_run:
  def hex_byte: ascii_downcase | explode | map(if .<=57 then .-48 else .-87 end) | .[0]*16 + .[1];
  def invalid: error("百分号编码包含无效的 UTF-8");
  reduce (.[1:] | split("%")[] | hex_byte) as $byte ({out:[], left:0};
    if .left>0 then
      if $byte<128 or $byte>191 then invalid else . end |
      .code = (.code*64 + $byte-128) | .left-=1 |
      if .left>0 then .
      elif .code<.minimum or .code>1114111 or (.code>=55296 and .code<=57343) then invalid
      else .out += [.code] end
    elif $byte<128 then .out += [$byte]
    elif $byte>=194 and $byte<=223 then .left=1 | .code=($byte-192) | .minimum=128
    elif $byte>=224 and $byte<=239 then .left=2 | .code=($byte-224) | .minimum=2048
    elif $byte>=240 and $byte<=244 then .left=3 | .code=($byte-240) | .minimum=65536
    else invalid end) |
  if .left==0 then .out|implode else invalid end;
def urldecode:
  if test("%(?![0-9A-Fa-f]{2})") then error("百分号编码无效") else
    gsub("(?<bytes>(?:%[0-9A-Fa-f]{2})+)"; .bytes|decode_percent_run)
  end;
input | capture("^(?<scheme>[a-zA-Z0-9]+)://(?<body>[^#]*)(?:#(?<name>.*))?$") as $url |
($url.body|split("?")) as $parts |
($parts[1] // "" | split("&") | map(select(length>0)|split("=")|{key:.[0],value:(.[1:]|join("=")|urldecode)}) | from_entries) as $q |
($parts[0]|rtrimstr("/")|capture("^(?<auth>.*)@(?<host>\\[[^]]+\\]|[^:]+):(?<port>[0-9]+)$")) as $a |
($a.host|ltrimstr("[")|rtrimstr("]")) as $server |
($a.port|tonumber) as $port |
($q.type // "tcp") as $net |
($q.security // (if $url.scheme=="trojan" or $url.scheme=="hysteria2" or $url.scheme=="hy2" then "tls" else "none" end)) as $sec |
{protocol:(if $url.scheme=="ss" then "shadowsocks" elif $url.scheme=="socks5" then "socks" elif $url.scheme=="hy2" or $url.scheme=="hysteria2" then "hysteria" else $url.scheme end),
 settings:({address:$server,port:$port} +
 if $url.scheme=="vless" then {id:($a.auth|urldecode),encryption:($q.encryption // "none"),flow:($q.flow // "")}
 elif $url.scheme=="trojan" then {password:($a.auth|urldecode)}
 elif $url.scheme=="hysteria2" or $url.scheme=="hy2" then {version:2}
 elif $url.scheme=="ss" then ($a.auth|gsub("-";"+")|gsub("_";"/")|@base64d|capture("^(?<method>[^:]+):(?<password>.*)$"))
 elif $url.scheme=="socks5" then ($a.auth|split(":")) as $user | {user:($user[0]|urldecode),pass:($user[1:]|join(":")|urldecode)}
 else error("不支持的分享协议："+$url.scheme) end),
 streamSettings:{network:$net,security:$sec}} |
 if $sec=="reality" then .streamSettings.realitySettings={serverName:($q.sni // $server),fingerprint:($q.fp // "chrome"),publicKey:$q.pbk,shortId:($q.sid // "")}
 elif $sec=="tls" then
   if ($q.insecure=="1" or $q.allowInsecure=="1") and ($q.pinSHA256 // "")=="" then error("当前官方 Xray 要求自签证书提供 pinSHA256") else . end |
   .streamSettings.tlsSettings={serverName:($q.sni // $server)} |
   if $q.alpn then .streamSettings.tlsSettings.alpn=($q.alpn|split(",")) else . end |
   if $q.pinSHA256 then .streamSettings.tlsSettings.pinnedPeerCertSha256=$q.pinSHA256 else . end
 else . end |
 if $net=="ws" then .streamSettings.wsSettings={path:($q.path // "/"),host:($q.host // $server)}
 elif $net=="grpc" then .streamSettings.grpcSettings={serviceName:($q.serviceName // "")}
 elif $net=="xhttp" then .streamSettings.xhttpSettings={path:($q.path // "/"),host:($q.host // $server),mode:($q.mode // "auto")} |
   if $q.extra then .streamSettings.xhttpSettings.extra=($q.extra|fromjson) else . end
 else . end |
 if .protocol=="hysteria" then .streamSettings.network="hysteria" | .streamSettings.hysteriaSettings={version:2,auth:($a.auth|urldecode)} |
   if $q.obfs=="salamander" then .streamSettings.finalmask.udp=[{type:"salamander",settings:{password:$q["obfs-password"]}}] else . end |
   if $q.mport then .streamSettings.finalmask.udp=((.streamSettings.finalmask.udp // [])+[{type:"udphop",settings:{mode:"intervalRemote",interval:30,remotePorts:$q.mport}}]) else . end
 else . end
