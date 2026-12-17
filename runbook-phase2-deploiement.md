# Runbook – Phase 2 : déploiement de l'API Maison Lefèvre

## Infos

| | |
|---|---|
| Serveur | `vm-28` (voir runbook phase 1), accès `ssh vm28` |
| URL publique | `http://141.95.126.70:8128` |
| Repo | `https://github.com/tuirz/Based-repo-for-deploiement-on-vps` (fork) |
| Dossier sur la VM | `~/apps/Based-repo-for-deploiement-on-vps` |
| Stack | Docker Compose : `nginx` → `api` (Node) → `db` (PostgreSQL 16) + `adminer` |

## Architecture

```
Internet ── :8128 ──▶ hôte Proxmox ── :80 ──▶ Nginx VM ──▶ 127.0.0.1:7700
                                                              │
                                   docker compose ────────────┤
                                     nginx (container) ─▶ api ─▶ db
                                     adminer (127.0.0.1:8080) ──┘
```

- L'hôte Proxmox redirige le port public **8128** vers le port **80** de la VM.
- Le Nginx de la VM relaie tout vers `127.0.0.1:7700` (Nginx du container).
- Le Nginx du container route `/auth`, `/books`, `/categories`, limite le débit sur `/auth` et la taille des requêtes.
- Docker ne publie que sur `127.0.0.1` : rien n'est exposé en direct.
- **Pas de HTTPS** : l'hôte ne fait que transférer le port, pas de domaine donc pas de Let's Encrypt. Sur un vrai VPS : domaine + Certbot.

## 1. Préparer le serveur

### Swap (2 Go, la VM n'a que 1,9 Go de RAM)

```bash
sudo fallocate -l 2G /swapfile
sudo chmod 600 /swapfile
sudo mkswap /swapfile
sudo swapon /swapfile
echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab
free -h
```

### Docker (dépôt officiel)

```bash
sudo apt install -y ca-certificates curl git
sudo install -m 0755 -d /etc/apt/keyrings
sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu noble stable" | sudo tee /etc/apt/sources.list.d/docker.list
sudo apt update
sudo apt install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
sudo usermod -aG docker ubuntu     # puis se déco/reco
docker --version && docker compose version && git --version
```

## 2. Récupérer le code

```bash
mkdir -p ~/apps && cd ~/apps
git clone https://github.com/tuirz/Based-repo-for-deploiement-on-vps.git
cd Based-repo-for-deploiement-on-vps
git remote -v      # doit pointer sur le fork
```

## 3. Fichier `.env`

```bash
cp .env.example .env
openssl rand -hex 32     # une valeur par secret
nano .env
```

À remplacer : `JWT_SECRET`, `DB_PASSWORD`, `SEED_ADMIN_PASSWORD`, `SEED_USER_PASSWORD`.
Le `.env` n'est jamais commité (`.gitignore`). Les secrets sont stockés dans le gestionnaire de mots de passe.

## 4. Lancer

```bash
docker compose up -d --build
docker compose ps          # 4 containers Up, db (healthy)
docker compose logs api    # "Seed ... créé" puis "API démarrée"
```

## 5. Tester depuis la VM

```bash
curl -i http://127.0.0.1:7700/auth          # 200 "Health check successful"
curl -s http://127.0.0.1:7700/categories    # 4 catégories
```

## 6. Nginx de la VM

```bash
sudo apt install -y nginx
sudo nano /etc/nginx/sites-available/default
```

Dans le bloc `server` (`listen 80 default_server;`), remplacer `location /` par :

```nginx
location / {
    proxy_pass http://127.0.0.1:7700;
    proxy_set_header Host $host;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto $scheme;
}
```

```bash
sudo nginx -t && sudo systemctl reload nginx
```

Depuis le poste :

```bash
curl -s http://141.95.126.70:8128/categories
```

## 7. Vérifications fonctionnelles (Postman)

| Requête | Jeton | Attendu | Obtenu |
|---|---|---|---|
| `POST /auth/login` (user) | – | 200 + token | ✅ |
| `GET /books` | user | 200, livres + catégorie | ✅ |
| `GET /books` | aucun | 401 | ✅ |
| `POST /books` | aucun | 401 | ✅ |
| `POST /books` | user | 403 | ✅ |
| `POST /auth/login` (admin) | – | 200, `isAdmin: true` | ✅ |
| `POST /books` | admin | 201 | ✅ |

Jeton à passer en `Authorization: Bearer <token>`, valable 1 h.

## 8. Adminer (non exposé, via tunnel SSH)

```bash
ssh -L 8080:127.0.0.1:8080 vm28
```

http://localhost:8080 → PostgreSQL, serveur `db`, utilisateur `postgres`, base `app`.
Vérifié : `users` (mots de passe hachés en argon2id), `books` (livre de test présent), `categories`, `migrations`.

## Commandes utiles

```bash
cd ~/apps/Based-repo-for-deploiement-on-vps
docker compose ps                       # état
docker compose logs -f api              # logs en direct
docker compose restart api              # redémarrer l'API
git pull && docker compose up -d --build   # mettre à jour (base du script de la phase 3)
```

## Problèmes rencontrés

| Problème | Cause | Solution |
|---|---|---|
| Le guide suppose un Nginx + SSL déjà en place sur l'hôte | Pas le cas sur cette VM | Installation de Nginx sur la VM, en HTTP |
| Port interne inconnu derrière le 8128 | Redirection gérée par l'hôte Proxmox | Test avec `sudo python3 -m http.server 80` + `curl` depuis le poste → 8128 = port 80 |
| 404 Nginx après modification de la config | Config non rechargée | `sudo nginx -t && sudo systemctl reload nginx` |
| `POST /books` en user renvoie 403 avec le message « Authentification requise » | Message générique dans le code de l'API | Code HTTP correct, message à corriger côté code |

## Points ouverts

- [ ] Mots de passe des comptes seed à renforcer avant la démo. Le seed ne recrée pas les comptes existants : modifier `.env` puis `docker compose down -v && docker compose up -d --build` (**supprime la base**).
- [ ] Pare-feu `ufw` non activé : l'hôte ne transfère que les ports 22 et 80. À activer sur un vrai VPS (`allow 22/tcp`, `allow 80/tcp`, `allow 443/tcp`).
- [ ] HTTPS : impossible sans domaine dans cet environnement.

## Questions de compréhension

**1. Pourquoi publier le port 7700 sur `127.0.0.1` et pas sur `0.0.0.0` ?**
Sur `127.0.0.1`, seul le serveur lui-même peut joindre le container : le Nginx de la VM est le seul point d'entrée. Sur `0.0.0.0`, l'API serait accessible directement depuis Internet sur le port 7700, en contournant le reverse proxy. Et Docker écrit ses propres règles iptables : un port publié sur `0.0.0.0` passe **même si `ufw` le bloque**.

**2. Où sont stockées les données de PostgreSQL ? Que fait `docker compose down -v` ?**
Dans un volume Docker nommé (`based-repo-for-deploiement-on-vps_pgdata`, sous `/var/lib/docker/volumes/`). Il survit à l'arrêt et à la recréation des containers. `down -v` supprime aussi les volumes : toute la base est perdue. Au prochain `up`, les migrations et le seed repartent de zéro.

**3. Si on redémarre `api`, le seed recrée-t-il les utilisateurs ?**
Non. Le seed est idempotent : il vérifie si les comptes existent avant de les créer. Conséquence : changer `SEED_*_PASSWORD` dans le `.env` ne modifie pas les comptes existants.

**4. Pourquoi des migrations plutôt que `synchronize: true` en production ?**
`synchronize` modifie le schéma automatiquement au démarrage d'après le code : un champ renommé ou supprimé peut effacer une colonne et ses données, sans contrôle ni retour arrière. Les migrations sont des fichiers versionnés dans Git, relus, rejouables dans le même ordre sur chaque environnement, et tracées dans la table `migrations`.

**5. Pourquoi `.env` n'est-il pas dans Git ? Comment l'application le reçoit-elle ?**
Il contient les secrets (JWT, base, comptes). Dans Git, ils seraient visibles de tous ceux qui ont accès au repo, et pour toujours dans l'historique. Le `.env` est créé à la main sur le serveur ; Docker Compose le lit au lancement et injecte les valeurs comme variables d'environnement dans les containers.
