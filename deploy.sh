#!/usr/bin/env bash
# déploiement de l'api : met à jour le code depuis main, reconstruit et relance les containers
# exécution via `bash deploy.sh`

# -e : arrêt à la première erreur
# -u : erreur si une variable n'est pas définie (évite un "rm -rf $VAR/" avec VAR vide)
# -o pipefail : un pipeline échoue si une de ses commandes échoue, pas seulement la dernière
set -euo pipefail

# tout le script est dans une fonction que bash lit avant exécution
# si un git pull modifie deploy.sh pendant qu'il tourne l'exécution en cours n'est pas perturbée grâce au `concurrency`
main() {
  local BRANCH="main"
  local HEALTH_URL="http://127.0.0.1:7700/auth"

  log()  { echo "[deploy] $(date '+%H:%M:%S') $*"; }
  fail() { echo "[deploy] ERREUR : $*" >&2; exit 1; }
  trap 'echo "[deploy] ERREUR : échec à la ligne $LINENO" >&2' ERR
  
  # seplacer dans le dossier du projet
  cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"

  [ -f .env ] || fail ".env absent dans $(pwd) : copier .env.example en .env et le remplir"

  log "Mise à jour du code depuis origin/$BRANCH"
  [ "$(git rev-parse --abbrev-ref HEAD)" = "$BRANCH" ] || fail "la branche courante n'est pas $BRANCH"
  if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
    git status --short
    fail "modifications locales non commitées, déploiement annulé"
  fi
  git fetch origin "$BRANCH"
  git merge --ff-only "origin/$BRANCH" || fail "historique local divergent de origin/$BRANCH"

  # build avant de toucher aux containers car si le build casse on s'arrête ici et l'ancienne version continue de tourner
  log "Build des images"
  docker compose build

  # docker compose ne touche qu'aux containers de ce projet, pas aux autres du serveur
  # jamais de "down -v" car ça supprime le volume de la base de données
  log "Relance des containers"
  docker compose up -d

  # default.conf est monté en volume : Docker ne voit pas qu'il a changé
  # on recrée le container nginx pour qu'il relise la configuration
  docker compose up -d --force-recreate --no-deps nginx

  log "Vérification de l'application ($HEALTH_URL)"
  for _ in $(seq 1 30); do
    if curl -fsS -o /dev/null "$HEALTH_URL"; then
      log "OK : l'application répond"
      # suppression des images sans tag (anciennes versions), jamais les volumes
      log "Nettoyage des images orphelines"
      docker image prune -f
      log "Déploiement terminé (commit $(git rev-parse --short HEAD))"
      return 0
    fi
    sleep 2
  done

  echo "[deploy] ERREUR : l'application ne répond pas sur $HEALTH_URL après 60 s" >&2
  docker compose ps
  docker compose logs --tail=50 api nginx
  exit 1
}

main "$@"
exit
