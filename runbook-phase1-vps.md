# Runbook – Phase 1 : prise en main et sécurisation du VPS

## Infos serveur

| | |
|---|---|
| Hôte | `vm-28` (VM KVM sur un hôte Proxmox partagé) |
| OS | Ubuntu 24.04.5 LTS, noyau 6.8.0-155 |
| Ressources | 1,9 Go RAM, pas de swap, 30 Go disque |
| Accès | `ubuntu@141.95.126.70`, port **2228** |
| IP interne | `10.10.10.128` |
| Utilisateur | `ubuntu` (sudo) |

## Se connecter

Config côté poste (`~/.ssh/config`) :

```
Host vm28
    HostName 141.95.126.70
    User ubuntu
    Port 2228
    IdentityFile ~/.ssh/vm-28
```

```bash
ssh vm28
```

La passphrase de la clé `vm-28` est demandée. La connexion par mot de passe est désactivée.

## Étapes réalisées

### 1. État des lieux

```bash
hostnamectl
sudo -l
free -h
df -h
ip a
sudo ss -tlnp
sudo ufw status
```

Résultat : machine vierge, seul SSH exposé, `ufw` inactif, Docker absent, redémarrage en attente (nouveau noyau).

### 2. Mise à jour + redémarrage

```bash
sudo apt update
sudo apt upgrade -y
passwd
passwd root
sudo reboot
```

- `passwd` : remplacement du mot de passe fourni par un mot de passe fort.
- `reboot` : charge le nouveau noyau. On reste en 24.04 LTS (supportée jusqu'en 2029) ; la montée en 26.04 est reportée après la démo, trop risquée sans accès console.

### 3. Clé SSH (sur le poste)

```bash
ssh-keygen -t ed25519 -C "vm-28" -f ~/.ssh/vm-28
cat ~/.ssh/vm-28.pub | ssh -p 2228 ubuntu@141.95.126.70 "cat >> ~/.ssh/authorized_keys"
ssh vm28
```

- Clé dédiée à ce serveur, protégée par une passphrase.
- Sur la VM, `~/.ssh` doit être en `700` et `authorized_keys` en `600`. Seule la clé `vm-28` doit y figurer.

### 4. Désactiver la connexion par mot de passe (sur la VM)

```bash
sudo nano /etc/ssh/sshd_config      # PasswordAuthentication no
sudo grep -ri passwordauth /etc/ssh/sshd_config.d/   # vérifier qu'aucun fichier ne remet "yes"
sudo sshd -t
sudo systemctl restart ssh
sudo sshd -T | grep -i passwordauthentication        # -> passwordauthentication no
```

Test depuis un **second terminal** :

```bash
ssh vm28                                                         # OK
ssh -o PubkeyAuthentication=no -p 2228 ubuntu@141.95.126.70      # Permission denied (publickey)
```

### 5. fail2ban

```bash
sudo tail -n 20 /var/log/auth.log   # vérifier qu'on voit les vraies IPs, pas celle de l'hôte
sudo apt install fail2ban -y
sudo nano /etc/fail2ban/jail.local
```

```
[sshd]
enabled = true
maxretry = 5
findtime = 10m
bantime = 1h
journalmatch = _SYSTEMD_UNIT=ssh.service + _COMM=sshd
```

```bash
sudo systemctl restart fail2ban
sudo fail2ban-client status sshd    # Journal matches doit afficher ssh.service
```

Règle : 5 échecs en 10 min = IP bannie 1 h.

## Problèmes rencontrés

| Problème | Cause | Solution |
|---|---|---|
| fail2ban actif mais ne détecte rien | Sur Ubuntu 24.04 le service s'appelle `ssh.service`, fail2ban cherche `sshd.service` | Ajout de la ligne `journalmatch` dans `jail.local` |
| `ssh-copy-id` dit « clé déjà présente » alors qu'elle ne l'est pas | Il teste avec une autre clé déjà autorisée et conclut à tort | Copie manuelle de la clé avec `cat ... \| ssh ... "cat >> ~/.ssh/authorized_keys"` |
| Clé générée dans `~` au lieu de `~/.ssh` | Nom saisi sans chemin à l'invite de `ssh-keygen` | Toujours passer `-f ~/.ssh/<nom>` |

## État final

- [x] Système à jour, noyau 6.8.0-155
- [x] Mot de passe `ubuntu` et `root` changés
- [x] Connexion par clé uniquement
- [x] fail2ban actif sur SSH
- [ ] `ufw` : pas encore activé, à voir si ce sera demandé dans les prochaines phases
- [ ] Swap : à ajouter avant Docker (1,9 Go de RAM seulement)

## Rollback / dépannage

- Remettre `PasswordAuthentication yes` et redémarrer SSH.
- Débannir une IP : `sudo fail2ban-client set sshd unbanip <IP>`
