def vless_enc_config($key_lengths; $time_pattern):
  if type!="string" then null else
    split(".") as $parts |
    if ($parts|length)<4 or $parts[0]!="mlkem768x25519plus"
      or (["native","xorpub","random"]|index($parts[1]))==null
      or ($parts[2]|test($time_pattern)|not) then null else
      [$parts[3:][]|select(length>=20)] as $keys |
      if ($keys|length)>0 and all($keys[];
        . as $key | test("^[A-Za-z0-9_-]+$") and ($key_lengths|index($key|length))!=null)
      then {mask:$parts[1],keys:$keys} else null end
    end
  end;

def vless_pair_valid:
  if .protocol!="vless" then true else
    (.decryption|if .==null then "none" else . end) as $d |
    (.encryption|if .==null then "none" else . end) as $e |
    if $d=="none" and $e=="none" then true else
      ($d|vless_enc_config([43,86];"^[0-9]+(?:-[0-9]+)?s?$")) as $dk |
      ($e|vless_enc_config([43,1579];"^[01]rtt$")) as $ek |
      if $dk==null or $ek==null then false else
        $dk.mask==$ek.mask and
        ($dk.keys|map(length))==($ek.keys|map(if length==1579 then 86 else length end))
      end
    end
  end;

def vless_enc_mode:
  if .protocol!="vless" then "none"
  elif (vless_pair_valid|not) then "invalid"
  elif (.decryption // "none")=="none" then "none"
  else
    (.decryption|split(".")|.[3:]|map(select(length>=20)|length)|unique) as $lengths |
    if $lengths==[43] then "x25519"
    elif $lengths==[86] then "mlkem768"
    else "custom" end
  end;

def vless_enc_mask:
  if .protocol!="vless" then "none"
  elif (vless_pair_valid|not) then "invalid"
  elif (.decryption // "none")=="none" then "none"
  else .decryption|split(".")|.[1] end;

def vless_pair_with_mask($mask):
  if (["native","xorpub","random"]|index($mask))==null then
    error("VLESS Encryption 流量外观应为 native、xorpub 或 random")
  elif ((.+{protocol:"vless"})|vless_pair_valid|not) or (.decryption // "none")=="none" then
    error("Encryption 参数未启用、不完整或不一致，无法修改流量外观")
  else (.decryption,.encryption) |= (split(".")|.[1]=$mask|join(".")) end;
