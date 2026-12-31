def endpoint_key:
  if .=="vless" or .=="vmess" then "vnext"
  elif .=="socks" or .=="trojan" or .=="shadowsocks" or .=="http" then "servers"
  else null end;

# Xray matches JSON field names case-insensitively. Only normalize fields we read.
def canonical_keys($names):
  if .==null then . else
    length as $before |
    with_entries((.key|ascii_downcase) as $k | if $names|index($k) then .key=$k else . end) |
    if length!=$before then error("出口字段存在重复的大小写写法，无法自动迁移") else . end
  end;

# Convert a legacy single endpoint without losing other outbound settings.
def flat_outbound($proto; $key):
  def combine($other):
    ($other|keys|map(ascii_downcase)) as $keys |
    if any(keys[]; ascii_downcase as $k | $keys|index($k)!=null) then error("出口字段重复，无法自动迁移")
    else . + $other end;
  .settings |= (
      .[$key] as $servers |
      if ($servers|type)!="array" or ($servers|length)!=1 or ($servers[0]|type)!="object"
      then error("旧格式出口需要一个服务器，请分别配置多个出口") else . end |
      ($servers[0] | canonical_keys(["users"]) | if ($proto=="vless" or $proto=="socks") and has("users") then
          .users as $users |
          if ($users|type)!="array" or ($users|length)>1 or any($users[]; type!="object") then error("无法无损迁移出口用户列表")
          else del(.users) | combine($users[0] // {}) end
        else . end) as $endpoint |
      del(.[$key]) | combine($endpoint));

def nested_outbound($proto; $key):
  .settings |= (
    if $proto=="vless" or $proto=="socks" then
      canonical_keys(["user"]) |
      del(.address,.port) as $user |
      {address,port} + (if $proto=="socks" and ($user.user // "")=="" then {} else {users:[$user]} end)
    else . end | {($key):[.]});

def core_version:
  ([capture("^v?(?<y>[0-9]+)\\.(?<m>[0-9]+)\\.(?<d>[0-9]+)")][0] // error("无法识别 Xray 核心版本")) |
  [.y,.m,.d] | map(tonumber);

def outbound_for($version):
  canonical_keys(["protocol","settings","tag","mux"]) as $out |
  ($out.protocol | ascii_downcase) as $proto | ($proto | endpoint_key) as $key |
  ($out.settings | canonical_keys(["address","port","servers","vnext","multiplex"])) as $settings |
  if $proto=="shadowsocks" and $version>=[26,6,22] and
     any($settings | if .address!=null then . else .servers[]? end; canonical_keys(["uot"]) | .uot==true)
  then error("出口 \($out.tag // $proto) 启用了 UoT，目标核心不支持 Shadowsocks UDP over TCP")
  elif $version<[26,12,22] and ($proto=="vless" or $proto=="vmess") and $settings.multiplex!=null
  then error("出口 \($out.tag // $proto) 使用了 settings.multiplex，目标核心不支持原生复用")
  elif $version>=[26,12,22] and ($out.mux | canonical_keys(["enabled"]) | .enabled==true)
  then error("出口 \($out.tag // $proto) 启用了旧版 mux，请先显式调整复用配置")
  elif $key==null then .
  elif $version<[25,10,15] and $settings.address!=null and ($settings|has($key))
  then error("出口 \($out.tag // $proto) 同时设置了 address 和 \($key)，请先确认要使用的服务器")
  elif $proto=="vmess" or $proto=="http" then .
  elif $version>=[26,12,22] and ($settings|has($key)) then
    $out | .settings=$settings | flat_outbound($proto; $key)
  elif $version<[25,10,15] and ($settings|has($key)|not) then
    $out | .settings=$settings | nested_outbound($proto; $key)
  else . end;
