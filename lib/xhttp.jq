# Xray replaces all shorthand options when the extra key is present, even if null.
def xhttp_extra:
  if has("extra") then .extra // {} else del(.path,.host,.mode) end;

# downloadSettings is itself a stream config and can contain nested transports.
def check_download_keys:
  (first(paths as $path |
    ($path[-1] | strings | ascii_downcase) as $field |
    select(($field|endswith("privatekey")) or $field=="mldsa65seed" or $field=="echserverkeys" or
           $field=="key" or $field=="keyfile") |
    ($path | map(if type=="string" then ascii_downcase else . end)) as $keys |
    select(($keys|index("downloadsettings"))!=null) |
    select(($field!="key" and $field!="keyfile") or $keys[-4:-2]==["tlssettings","certificates"]) |
    $path | map(tostring) | join(".")) // null) as $private |
  if $private!=null then error("XHTTP 下载配置包含私钥字段 \($private)，请改用客户端配置") else . end;

def xhttp_share_extra:
  if has("extra") then xhttp_extra else
    {headers, noGRPCHeader, xPaddingBytes, xPaddingObfsMode, xPaddingKey,
     xPaddingHeader, xPaddingPlacement, xPaddingMethod, uplinkHTTPMethod,
     sessionIDPlacement, sessionIDKey, sessionIDTable, sessionIDLength,
     seqPlacement, seqKey, uplinkDataPlacement, uplinkDataKey, uplinkChunkSize,
     scMaxEachPostBytes, scMinPostsIntervalMs, xmux, downloadSettings, h2Params}
    | with_entries(select(.value!=null))
  end | check_download_keys;

def xmux_range:
  if type=="string" and test("^[0-9]+(-[0-9]+)?$") then split("-") | map(tonumber)
  elif type=="number" and .==floor and .>=0 then [.]
  else error("XMUX 参数应为非负整数或整数范围") end |
  if min<0 or max>2147483647 or first>last then error("XMUX 整数范围无效") else . end;

def check_xmux:
  if type!="object" then error("xmux 应为 JSON 对象") else . end |
  if (keys - ["maxConcurrency","maxConnections","cMaxReuseTimes","hMaxRequestTimes","hMaxReusableSecs","hKeepAlivePeriod"])!=[]
  then error("未知的 XMUX 参数") else . end |
  if has("hKeepAlivePeriod") and (.hKeepAlivePeriod | (type!="number" or .!=floor))
  then error("hKeepAlivePeriod 应为整数秒") else . end |
  if all(del(.hKeepAlivePeriod)[]; (xmux_range|length)>0) and
     ((.maxConnections // 0 | xmux_range | last)==0 or (.maxConcurrency // 0 | xmux_range | last)==0)
  then . else error("maxConnections 和 maxConcurrency 不能同时启用") end;

def with_xhttp_options($p):
  if $p|has("mode") then
    if (["auto","packet-up","stream-up","stream-one"]|index($p.mode))==null then error("无效的 XHTTP 传输模式")
    else .mode=$p.mode end
  else . end |
  if $p|has("xmux") then
    ($p.xmux|check_xmux) as $mux |
    (if has("extra") then ["extra","xmux"] else ["xmux"] end) as $path |
    if $mux=={} then delpaths([$path]) else setpath($path;$mux) end
  else . end;
