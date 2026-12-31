# Keep this module self-contained: jq 1.8.2 can abort on transitive includes.
# Xray config is authoritative. Only presentation and public endpoints use metadata.
def socks_account_key:
  if .accounts!=null or .users==null then "accounts" else "users" end;
def users:
  if .protocol=="socks" then .settings | .[socks_account_key] // []
  else .settings.clients // .settings.users // [] end;
def node_name($id): (.name // $id) | tostring;
def normalized_stream:
  (.streamSettings // {}) |
  if .xhttpSettings.mode=="" then .xhttpSettings.mode="auto" else . end |
  if .splithttpSettings.mode=="" then .splithttpSettings.mode="auto" else . end;

# Reserve explicit names before assigning ID suffixes to duplicates.
def yaml_node_names:
  [.nodes | to_entries[] | .key as $id | {id:$id,name:(.value | node_name($id))}] | sort_by(.id) |
  INDEX(.[]; .name) as $reserved |
  reduce .[] as $node ({used:{}, nodes:[]};
    .used as $used |
    (if $used[$node.name] then
       $node.name | until($reserved[.] == null and $used[.] == null; . + " [\($node.id)]")
     else $node.name end) as $name |
    .used[$name]=true | .nodes += [$node + {name:$name}]) | .nodes[];
def transport:
  (.streamSettings.method // .streamSettings.network // "raw") |
  if .=="raw" then "tcp" elif .=="websocket" then "ws" elif .=="splithttp" then "xhttp" else . end;
def ports:
  if type=="number" then if .>=1 and .<=65535 and .==floor then [.] else error("端口超出范围") end else
    split(",") | map(split("-")|map(tonumber)|
      if all(.[];.>=1 and .<=65535 and .==floor) and (length==1 or (length==2 and .[0]<=.[1])) then
        if length==1 then . else [range(.[0];.[1]+1)] end else error("端口范围无效") end) | add
  end;
def wire:
  if .protocol=="hysteria" then ["udp"]
  elif .protocol=="shadowsocks" then ((.settings.network // "tcp,udp")|split(","))
  elif .protocol=="socks" and .settings.udp==true then ["tcp","udp"]
  elif .protocol=="dokodemo-door" then ((.settings.network // "tcp")|split(","))
  else ["tcp"] end;
def snapshot($meta;$id):
  .inbounds[] | select(.tag==("xl-"+$id)) | . as $i |
  $meta.nodes[$id] as $m |
  ($i.port|ports) as $ports |
  if ($ports|length)>1 and $m.public_port!=null then error("端口范围的公网端口应通过 NAT mappings 声明") else . end |
  ($i|wire) as $wire |
  [ $ports[] as $p | if $meta.nat.enabled then
      [$meta.nat.mappings[]|select(.local==$p and (.protocol as $w|$wire|index($w)!=null))] as $maps |
      if ($maps|length)!=($wire|length) then error("当前监听端口缺少已声明的 TCP/UDP NAT 映射") else
      if ($maps|map(.public)|unique|length)!=1 then error("同一节点的 TCP/UDP 公网端口不同，客户端无法表达") else $maps[0].public end end
    else ($m.public_port // $p) end ] as $public |
  ($i|normalized_stream) as $s |
  ($s.tlsSettings // {}) as $tls |
  ($s.realitySettings // {}) as $r |
  ($i|users) as $users |
  {id:$id,name:($m | node_name($id)),protocol:$i.protocol,listen:($i.listen // "0.0.0.0"),ports:$ports,
   server:(($m.public_address // $meta.nat.address // "")|ltrimstr("[")|rtrimstr("]")),port:$public[0],public_ports:$public,
   transport:($i|transport),security:($s.security // "none"),
   uuid:($users[0].id // ""),password:((if $i.protocol=="socks" then $users[0].pass else $users[0].password // $users[0].auth // $i.settings.password end) // ""),
   username:(if $i.protocol=="socks" then $users[0].user // "" else "" end),flow:($users[0].flow // ""),
   decryption:($i.settings.decryption|if .==null then "none" else . end),encryption:($m.encryption|if .==null then "none" else . end),
   cipher:($i.settings.method // ""),udp:($wire|index("udp")!=null),
   sni:(if $s.security=="reality" then $r.serverNames[0] // "" else $tls.serverName // "" end),
   target:($r.target // $r.dest // ""),
   alpn:($tls.alpn // []),short_id:($r.shortIds[0] // ""),private_key:($r.privateKey // ""),
   certificate:($tls.certificates[0].certificateFile // ""),key_file:($tls.certificates[0].keyFile // ""),
   ws:(($s.wsSettings // {})|.headers.Host=(.host // .headers.Host // "")),grpc:($s.grpcSettings // {}),xhttp:($s.xhttpSettings // $s.splithttpSettings // {}),
   hysteria:($s.hysteriaSettings // {}),finalmask:($s.finalmask // {}),
   stream:$s,inbound:$i,user_count:($users|length),client_fingerprint:"chrome"};

def edit_snapshot($meta;$id):
  .inbounds[] | select(.tag==("xl-"+$id)) | . as $i |
  ($i|users) as $users |
  {name:($meta.nodes[$id] | node_name($id)),protocol:$i.protocol,transport:($i|transport),
   security:($i.streamSettings.security // "none"),flow:($users[0].flow // ""),
   xhttp:($i|normalized_stream|.xhttpSettings // .splithttpSettings // {}),
   target:($i.streamSettings.realitySettings.target // $i.streamSettings.realitySettings.dest // ""),
   decryption:($i.settings.decryption // "none"),encryption:($meta.nodes[$id].encryption // "none")};
