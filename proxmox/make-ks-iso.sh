#!/bin/bash
# Build a kickstart ISO (label OEMDRV) for an unattended Rocky Linux 10 install
# of one Proxmox VM. Run as root on the Proxmox server that will run the VM.
# See README.md in this folder.
#
# Example:
#   ./make-ks-iso.sh --fqdn xx-node-1.example.org --ip 192.0.2.41/24 \
#       --gateway 192.0.2.1 --dns 8.8.8.8,8.8.4.4 --ip2 10.0.20.41/24 \
#       --timezone Europe/Helsinki --ssh-key /root/admin-keys.pub --vmid 101
set -euo pipefail
shopt -u patsub_replacement 2>/dev/null || true   # '&' in values stays literal

here=$(cd "$(dirname "$0")" && pwd)
template="$here/rocky10-vm.ks.template"
fqdn= ip= gateway= dns= ip2= timezone=UTC keyboard=us nic1=ens18 nic2=ens19
disk=sda storage=local vmid= dry_run=0 password_stdin=0
ssh_key_files=()

usage() {
  cat <<'EOF'
Usage: make-ks-iso.sh --fqdn NAME --ip ADDR/PREFIX --gateway ADDR --dns A[,B]
                      [--ip2 ADDR/PREFIX] [--timezone ZONE] [--keyboard LAYOUT]
                      [--ssh-key FILE]... [--nic1 NAME] [--nic2 NAME] [--disk NAME]
                      [--storage STORAGE] [--vmid ID] [--password-stdin]
                      [--template FILE] [--dry-run]

  --fqdn        full host name, e.g. xx-node-1.example.org
  --ip          address of the first card (net0) with prefix, e.g. 192.0.2.41/24
  --gateway     default gateway (on the first card's network)
  --dns         DNS servers, comma-separated, e.g. 8.8.8.8,8.8.4.4
  --ip2         address of the second card (net1, e.g. the CEPH network) with
                prefix; no gateway, no DNS. Leave out when the VM has one card
  --timezone    e.g. Africa/Dar_es_Salaam (default UTC)
  --keyboard    console keyboard layout (default us)
  --ssh-key     file with public SSH keys to allow for root (one per line);
                can be given several times
  --nic1/--nic2 card names in Rocky Linux 10 (default ens18 / ens19)
  --disk        the VM's disk (default sda = scsi0). It is ERASED
  --storage     Proxmox storage for the ISO on this server (default local)
  --vmid        attach the ISO to this VM as CD drive ide0
  --password-stdin  read the root password from standard input (one line)
                instead of asking twice
  --dry-run     print the kickstart (password hash hidden), write nothing
EOF
}

die() { echo "make-ks-iso.sh: $*" >&2; exit 1; }

while [ $# -gt 0 ]; do
  case $1 in
    --fqdn) fqdn=$2; shift 2 ;;
    --ip) ip=$2; shift 2 ;;
    --gateway) gateway=$2; shift 2 ;;
    --dns) dns=$2; shift 2 ;;
    --ip2) ip2=$2; shift 2 ;;
    --timezone) timezone=$2; shift 2 ;;
    --keyboard) keyboard=$2; shift 2 ;;
    --ssh-key) ssh_key_files+=("$2"); shift 2 ;;
    --nic1) nic1=$2; shift 2 ;;
    --nic2) nic2=$2; shift 2 ;;
    --disk) disk=$2; shift 2 ;;
    --storage) storage=$2; shift 2 ;;
    --vmid) vmid=$2; shift 2 ;;
    --template) template=$2; shift 2 ;;
    --password-stdin) password_stdin=1; shift ;;
    --dry-run) dry_run=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; die "unknown option: $1" ;;
  esac
done

[ -n "$fqdn" ] && [ -n "$ip" ] && [ -n "$gateway" ] && [ -n "$dns" ] || { usage >&2; die "--fqdn, --ip, --gateway and --dns are required"; }
[ -r "$template" ] || die "template not found: $template"
[[ $fqdn == *.* ]] || die "--fqdn must be the full name, e.g. xx-node-1.example.org"

ipv4_re='^([0-9]{1,3}\.){3}[0-9]{1,3}$'
split_cidr() {  # ADDR/PREFIX -> "ADDR NETMASK"
  local addr=${1%/*} prefix=${1#*/} mask=() i bits
  [[ $1 == */* && $addr =~ $ipv4_re && $prefix =~ ^[0-9]+$ ]] && [ "$prefix" -ge 1 ] && [ "$prefix" -le 32 ] \
    || die "not an address with prefix: $1 (expected e.g. 192.0.2.41/24)"
  for i in 0 1 2 3; do
    bits=$(( prefix - i * 8 )); [ $bits -gt 8 ] && bits=8; [ $bits -lt 0 ] && bits=0
    mask+=( $(( 256 - (1 << (8 - bits)) )) )
  done
  echo "$addr ${mask[0]}.${mask[1]}.${mask[2]}.${mask[3]}"
}
cidr=$(split_cidr "$ip") || exit 1
read -r ip_addr netmask <<<"$cidr"
[[ $gateway =~ $ipv4_re ]] || die "--gateway is not an IPv4 address: $gateway"
IFS=, read -ra dns_list <<<"$dns"
for d in "${dns_list[@]}"; do [[ $d =~ $ipv4_re ]] || die "--dns: not an IPv4 address: $d"; done

second_network="# (no second card)"
if [ -n "$ip2" ]; then
  cidr=$(split_cidr "$ip2") || exit 1
  read -r ip2_addr netmask2 <<<"$cidr"
  second_network="network --device=$nic2 --bootproto=static --ip=$ip2_addr --netmask=$netmask2 --nodefroute --nodns --activate --onboot=yes"
fi

ssh_keys=()
for f in ${ssh_key_files[@]+"${ssh_key_files[@]}"}; do
  [ -r "$f" ] || die "cannot read SSH key file: $f"
  while IFS= read -r key; do
    [[ $key =~ ^(ssh-|ecdsa-|sk-) ]] || continue
    [[ $key == *'"'* ]] && die "SSH key with a double quote in $f"
    ssh_keys+=("sshkey --username=root \"$key\"")
  done <"$f"
done
[ ${#ssh_key_files[@]} -eq 0 ] || [ ${#ssh_keys[@]} -gt 0 ] || die "no SSH public keys found in ${ssh_key_files[*]}"

if [ $dry_run -eq 1 ]; then
  root_hash='$6$(hidden)'
else
  [ "$(id -u)" -eq 0 ] || die "run as root (on the Proxmox server)"
  command -v genisoimage >/dev/null || die "genisoimage not found (apt install genisoimage)"
  command -v pvesm >/dev/null || die "pvesm not found: run this on a Proxmox VE server"
  if [ $password_stdin -eq 1 ]; then
    IFS= read -r pw1
  else
    read -rsp "Root password for $fqdn: " pw1; echo
    read -rsp "Again: " pw2; echo
    [ "$pw1" = "$pw2" ] || die "the passwords differ"
    unset pw2
  fi
  [ ${#pw1} -ge 8 ] || die "the password must have at least 8 characters"
  root_hash=$(printf '%s\n' "$pw1" | openssl passwd -6 -stdin)
  unset pw1
fi

render() {
  local line
  while IFS= read -r line || [ -n "$line" ]; do
    case $line in
      @SECOND_NETWORK@) printf '%s\n' "$second_network"; continue ;;
      @SSH_KEYS@) [ ${#ssh_keys[@]} -gt 0 ] && printf '%s\n' "${ssh_keys[@]}"; continue ;;
    esac
    line=${line//@KEYBOARD@/$keyboard}
    line=${line//@TIMEZONE@/$timezone}
    line=${line//@NIC1@/$nic1}
    line=${line//@IP@/$ip_addr}
    line=${line//@NETMASK@/$netmask}
    line=${line//@GATEWAY@/$gateway}
    line=${line//@DNS@/$dns}
    line=${line//@FQDN@/$fqdn}
    line=${line//@ROOT_HASH@/$root_hash}
    line=${line//@DISK@/$disk}
    printf '%s\n' "$line"
  done <"$template"
}

if [ $dry_run -eq 1 ]; then
  render
  exit 0
fi

short=${fqdn%%.*}
iso_name="ks-$short.iso"
iso_path=$(pvesm path "$storage:iso/$iso_name") || die "storage $storage has no ISO content on this server"
tmp=$(umask 077; mktemp -d)
trap 'rm -f "$tmp/ks.cfg"; rmdir "$tmp" 2>/dev/null || true' EXIT
(umask 077; render >"$tmp/ks.cfg")
grep -q '@[A-Z0-9_]*@' "$tmp/ks.cfg" && die "unfilled placeholder in the kickstart"
(umask 077; genisoimage -quiet -V OEMDRV -J -r -o "$iso_path" "$tmp/ks.cfg")
chmod 600 "$iso_path"
echo "Wrote $storage:iso/$iso_name ($iso_path), label OEMDRV."
echo "It contains the root password hash: delete it after the install."

if [ -n "$vmid" ]; then
  if qm config "$vmid" | grep -q '^ide0:'; then
    die "VM $vmid already has ide0; attach by hand: qm set $vmid --ide0 $storage:iso/$iso_name,media=cdrom"
  fi
  qm set "$vmid" --ide0 "$storage:iso/$iso_name,media=cdrom" >/dev/null
  echo "Attached to VM $vmid as ide0."
else
  echo "Attach it to the VM:  qm set <vmid> --ide0 $storage:iso/$iso_name,media=cdrom"
fi
