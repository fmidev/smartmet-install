# Unattended Rocky Linux 10 install of a Proxmox VM (kickstart)

This folder installs **Rocky Linux 10 (minimal)** on a Proxmox VM without
clicking through the installer. It gives the VM the settings of the SmartMet
install guides (*Creating the virtual machines*, *Install Rocky Linux*):

- automatic LVM partitioning on the VM's one disk;
- host name = the VM's full name;
- a fixed address, gateway and DNS servers on the first network card
  (`net0`, the management / site LAN);
- optionally a fixed address on the second card (`net1`, the CEPH
  network), without gateway and DNS;
- the time zone;
- a root password, with root SSH login allowed, and optionally SSH keys
  for `root`;
- **Minimal Install**.

It installs only the operating system, for the Kubernetes nodes and the
processing VM alike. After it, continue with the guides: the base
configuration of the VM (updates, `qemu-guest-agent`), then the SmartMet
software (`smartmet-install-10.sh` in this repository for the processing
VM, the RKE2 Ansible for the Kubernetes nodes).

The processing VM of a SmartMet cluster mounts `/smartmet` from CEPH (install
guide), so its disk holds only the system. A standalone processing server
with `/smartmet` on its own disk needs the partitioning of the main
[`README.md`](../README.md) instead.

| File | What it is |
| ---- | ---------- |
| `rocky10-vm.ks.template` | the kickstart, with the per-VM values as `@…@` |
| `make-ks-iso.sh` | fills in the values for one VM and writes the kickstart onto a small ISO, on the Proxmox server |

## How it works

The Rocky Linux installer looks for a disk or CD labelled **`OEMDRV`** and,
if it finds `ks.cfg` on it, installs from that file by itself. So the VM
gets two CD drives: the Rocky Linux 10 minimal ISO to boot from, and a
small `OEMDRV` ISO with its own `ks.cfg`. Nothing has to be typed at the
installer's boot menu.

Each VM needs its own small ISO, because it holds that VM's name and
addresses. It also holds the **root password as a hash** (SHA-512, not the
password itself): keep it on the Proxmox server's own storage, readable
only by `root`, and delete it after the install.

## Before you begin

- The VM is created as the install guide describes, and **not started
  yet**: one disk on the SCSI controller (`scsi0`, which Rocky Linux calls
  `sda`), VirtIO network cards, UEFI (OVMF), the **Rocky Linux 10 minimal**
  ISO in its CD drive (`ide2`). **Options → Boot Order** has `scsi0`
  before `ide2`, as Proxmox sets it: the empty disk is skipped at the first
  start, and after the install the VM starts from it.
- The VM's values: full name, the address of each card with its prefix,
  the gateway, the DNS servers, the time zone.
- The root password for the VM (at least 8 characters). Keep it with the
  install credentials.
- Optionally a file with the public SSH keys that may log in as `root`.

> **The kickstart erases the VM's disk.** Use it only on a new VM, or on
> one you want to reinstall.

## 1. Get the two files onto the Proxmox server

In the shell of the Proxmox server that runs the VM (web interface:
click the server, then **`>_ Shell`**):

```sh
mkdir -p /root/kickstart && cd /root/kickstart
```

```sh
curl -fsSLO https://raw.githubusercontent.com/fmidev/smartmet-install/master/proxmox/make-ks-iso.sh
```

```sh
curl -fsSLO https://raw.githubusercontent.com/fmidev/smartmet-install/master/proxmox/rocky10-vm.ks.template
```

```sh
chmod +x make-ks-iso.sh
```

## 2. Make the kickstart ISO for the VM

Check the kickstart first. `--dry-run` prints it and writes nothing; the
password hash is not shown. With the example values (use your own):

```sh
./make-ks-iso.sh --fqdn xx-node-1.example.org --ip 192.0.2.41/24 --gateway 192.0.2.1 --dns 8.8.8.8,8.8.4.4 --ip2 10.0.20.41/24 --timezone Europe/Helsinki --dry-run
```

Check the `network` lines: the first card's address, gateway and DNS, and
the second card's address with `--nodefroute --nodns`.

Then make the ISO and attach it to the VM (here VM `101`):

```sh
./make-ks-iso.sh --fqdn xx-node-1.example.org --ip 192.0.2.41/24 --gateway 192.0.2.1 --dns 8.8.8.8,8.8.4.4 --ip2 10.0.20.41/24 --timezone Europe/Helsinki --vmid 101
```

It asks for the root password twice (nothing is shown while you type),
writes `local:iso/ks-xx-node-1.iso` and attaches it to the VM as the CD
drive `ide0`.

> **Expected output:**
> <pre>
> Wrote local:iso/ks-xx-node-1.iso (/var/lib/vz/template/iso/ks-xx-node-1.iso), label OEMDRV.
> It contains the root password hash: delete it after the install.
> Attached to VM 101 as ide0.
> </pre>

| Option | Value |
| ------ | ----- |
| `--fqdn` | full host name |
| `--ip` | first card (`net0`): address with prefix, e.g. `192.0.2.41/24` |
| `--gateway`, `--dns` | gateway; DNS servers, comma-separated |
| `--ip2` | second card (`net1`): address with prefix. Leave out for a VM with one card |
| `--timezone` | e.g. `Africa/Dar_es_Salaam` (default `UTC`) |
| `--ssh-key FILE` | public keys allowed to log in as `root`, one per line; can be repeated |
| `--vmid` | attach the ISO to this VM as `ide0`; without it, the script prints the `qm set` command |
| `--disk`, `--nic1`, `--nic2` | only if the VM differs from the guide: disk `sda`, cards `ens18` and `ens19` |
| `--keyboard`, `--storage` | console keyboard (default `us`); storage for the ISO (default `local`) |

In the web interface you can attach the ISO instead: VM → **Hardware →
Add → CD/DVD Drive** → Bus `IDE` `0`, Storage `local`, ISO image
`ks-<name>.iso`.

## 3. Install

1. Start the VM and open its **Console**.
2. At the boot menu, choose **Install Rocky Linux 10.1** (arrow key up,
   Enter). The default entry, *Test this media & install*, also works, but
   first checks the ISO for a few minutes.
3. The installer starts in text mode and runs by itself: it shows
   *Installation* with every item ticked, then *Progress*. It takes about
   5–10 minutes. When it finishes, the VM restarts into the new system and
   shows the login prompt `<name> login:`.

If the installer stops with a question instead, read it on the console
(see *If something goes wrong*).

## 4. After the install

1. Remove both CD drives' media: VM → **Hardware → CD/DVD Drive (ide0)**
   → **Remove**, and **CD/DVD Drive (ide2)** → **Edit → Do not use any
   media**. In the shell (VM `101`):

   ```sh
   qm set 101 --delete ide0
   ```

   ```sh
   qm set 101 --ide2 none,media=cdrom
   ```

2. Check that the VM starts from its disk: VM → **Options → Boot Order**:
   `scsi0` first.
3. Delete the kickstart ISO, which holds the password hash:

   ```sh
   rm /var/lib/vz/template/iso/ks-xx-node-1.iso
   ```

4. Log in over SSH as `root` and continue with the guide's base
   configuration.

## Reinstalling a VM

The same ISO reinstalls the VM. Because the disk now has a system on it,
the VM must start from the CD once:

1. **Options → Boot Order**: move `ide2` above `scsi0`. Start the VM and
   choose **Install Rocky Linux 10.1**.
2. As soon as the installer runs (the console shows *Installation* and
   *Progress*), undo both, so that the install cannot start once more:
   - **Hardware → CD/DVD Drive (ide0)** → **Edit → Do not use any media**
     (the installer has already read the kickstart);
   - **Options → Boot Order**: `scsi0` first again.
3. At the end the installer restarts the VM, but a restart from inside
   the VM keeps the old boot order, so the VM shows the installer's boot
   menu again. Now **Stop** the VM and **Start** it: it starts from its
   disk.

Without step 2, the boot menu's default entry starts a second install
after 60 seconds.

## If something goes wrong

| Problem | What to check |
| ------- | ------------- |
| The installer asks the usual questions (the graphical *Installation Summary*) | It did not find the kickstart: the small ISO is not attached, or not labelled `OEMDRV`. On the Proxmox server: `blkid /var/lib/vz/template/iso/ks-<name>.iso` must show `LABEL="OEMDRV"`. |
| After the install the VM has no network (no ping, no SSH) | The card names in the kickstart do not match. Rocky Linux 10 calls the cards `ens18` and `ens19`; Rocky Linux 9 called them `enp6s18` and `enp6s19`. Log in on the console, run `ip -br link`, and make the ISO again with `--nic1`/`--nic2`. |
| *Some packages, groups or modules are missing* | A package was added to `%packages` that the minimal ISO does not contain (for example `qemu-guest-agent`). Answer `yes` to continue and install it after the install with `dnf`, or remove it from the template. |
| The disk is not found (`sda`) | The VM's disk is not `scsi0` on the SCSI controller. Check **Hardware**, or give the right name with `--disk`. |
| `storage local has no ISO content` | Use a storage of this server that has the content type *ISO image* (`--storage`), or enable it on `local` (Datacenter → Storage). Not a storage shared with other servers: the ISO holds the password hash. |
