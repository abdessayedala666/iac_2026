# Déploiement

Toutes les commandes se lancent depuis la racine du dépôt, dans un terminal bash (Linux ou WSL).

- [1. Docker](#1-docker)
- [2. Kubernetes](#2-kubernetes)
- [3. Ansible + Kubernetes](#3-ansible--kubernetes)
- [4. Tout supprimer](#4-tout-supprimer)

---

## 1. Docker

Lancer :

```bash
docker compose up -d --build
docker compose ps -a        # tout est "Up", sauf seed : "Exited (0)"
```

- Vote : http://localhost:8000
- Résultats : http://localhost:4000

Compter les votes (2000 `a` et 1000 `b` au premier lancement) :

```bash
docker compose exec db psql -U postgres -c "SELECT vote, COUNT(*) FROM votes GROUP BY vote;"
```

Arrêter et supprimer les votes :

```bash
docker compose down -v
```

---

## 2. Kubernetes

### 2.1 Préparer Google Cloud (une seule fois)

Dans la console web :

1. Se connecter sur https://console.cloud.google.com avec un compte Google.
2. Créer un projet : https://console.cloud.google.com/projectcreate. Noter son **ID** (pas son nom).
3. Activer la facturation du projet : https://console.cloud.google.com/billing/linkedaccount

Installer `gcloud`, `kubectl` et le plugin GKE (Debian, Ubuntu ou WSL) :

```bash
sudo apt-get update && sudo apt-get install -y apt-transport-https ca-certificates gnupg curl
curl https://packages.cloud.google.com/apt/doc/apt-key.gpg | sudo gpg --dearmor -o /usr/share/keyrings/cloud.google.gpg
echo "deb [signed-by=/usr/share/keyrings/cloud.google.gpg] https://packages.cloud.google.com/apt cloud-sdk main" | sudo tee /etc/apt/sources.list.d/google-cloud-sdk.list
sudo apt-get update && sudo apt-get install -y google-cloud-cli kubectl google-cloud-cli-gke-gcloud-auth-plugin
```

Se connecter, choisir le projet et activer les API :

```bash
gcloud auth login
gcloud config set project <ID_DU_PROJET>
gcloud services enable compute.googleapis.com container.googleapis.com artifactregistry.googleapis.com
```

### 2.2 Variables (à refaire dans chaque nouveau terminal)

```bash
export PROJECT_ID=$(gcloud config get-value project)
export REGION=europe-west9
export ZONE=europe-west9-a
export CLUSTER=voting-cluster
export REGISTRY=$REGION-docker.pkg.dev/$PROJECT_ID/voting-image
```

### 2.3 Images

```bash
gcloud artifacts repositories create voting-image --repository-format=docker --location=$REGION
gcloud auth configure-docker $REGION-docker.pkg.dev

PROJECT_NUMBER=$(gcloud projects describe $PROJECT_ID --format="value(projectNumber)")
gcloud artifacts repositories add-iam-policy-binding voting-image \
  --location=$REGION \
  --member="serviceAccount:${PROJECT_NUMBER}-compute@developer.gserviceaccount.com" \
  --role="roles/artifactregistry.reader"

docker compose build
docker compose push
```

Mettre l'adresse de votre registre dans les fichiers YAML (ils contiennent l'ID de notre projet) :

```bash
sed -i "s#image: .*/voting-image/#image: $REGISTRY/#" k8s-only/*.yaml k8s-only/seed/*.yaml k8s-hybrid/*.yaml
```

### 2.4 Cluster (5 à 7 minutes)

```bash
gcloud container clusters create $CLUSTER --zone $ZONE --num-nodes 1 --machine-type e2-standard-2
gcloud container clusters get-credentials $CLUSTER --zone $ZONE
kubectl get nodes
```

### 2.5 Application

Pour la partie Ansible seule, passer directement à la [partie 3](#3-ansible--kubernetes).

```bash
kubectl apply -f k8s-only/
kubectl get pods -w              # attendre 7 pods "Running", puis Ctrl+C
kubectl get svc vote result      # ouvrir http://<EXTERNAL-IP> de vote et de result
```

### 2.6 Votes

```bash
kubectl delete job seed --ignore-not-found
kubectl apply -f k8s-only/seed/
kubectl get jobs                 # attendre "1/1"
kubectl exec deploy/db -- psql -U postgres -c "SELECT vote, COUNT(*) FROM votes GROUP BY vote;"
```

---

## 3. Ansible + Kubernetes

Faire d'abord les étapes **2.1 à 2.4**. Il faut aussi une clé SSH `~/.ssh/id_ed25519` (sinon : `ssh-keygen -t ed25519`).

### 3.1 Préparation

```bash
sudo apt update && sudo apt install -y ansible
ansible-galaxy collection install -r ansible/requirements.yml

# vider le cluster si l'application de la partie 2 est déployée
kubectl delete -f k8s-only/seed/ -f k8s-hybrid/ -f k8s-only/ --ignore-not-found
```

### 3.2 VM et pare-feu

```bash
gcloud compute instances create db-1 \
  --zone $ZONE --machine-type e2-small \
  --image-family debian-12 --image-project debian-cloud \
  --tags postgres \
  --metadata ssh-keys="ansible:$(cat ~/.ssh/id_ed25519.pub)"

POD_RANGE=$(gcloud container clusters describe $CLUSTER --zone $ZONE --format="value(clusterIpv4Cidr)")
MY_IP=$(curl -4 -s --noproxy '*' ifconfig.me)
gcloud compute firewall-rules create allow-postgres \
  --network default --allow tcp:5432 \
  --source-ranges "$POD_RANGE,$MY_IP/32" --target-tags postgres
```

### 3.3 Adresses IP de la VM

```bash
DB_EXT=$(gcloud compute instances describe db-1 --zone $ZONE --format="value(networkInterfaces[0].accessConfigs[0].natIP)")
DB_INT=$(gcloud compute instances describe db-1 --zone $ZONE --format="value(networkInterfaces[0].networkIP)")
sed -i "s/ansible_host=.*/ansible_host=$DB_EXT/" ansible/inventories/hosts.ini
sed -i -E "s/(- \")[0-9.]+(\")/\1$DB_INT\2/" k8s-hybrid/db.yaml
```

Vérifier que les adresses sont les bonnes dans les deux fichiers :

```bash
gcloud compute instances list --filter="name=db-1"
grep ansible_host= ansible/inventories/hosts.ini      # doit être EXTERNAL_IP
grep -A 2 "endpoints:" k8s-hybrid/db.yaml             # doit être INTERNAL_IP
```

> **Si le script n'a pas marché, changer les deux adresses à la main :**
>
> - IP **externe** dans `ansible/inventories/hosts.ini` : `db-1 ansible_host=<EXTERNAL_IP>`
> - IP **interne** à la fin de `k8s-hybrid/db.yaml` : `- "<INTERNAL_IP>"` (garder les guillemets)

### 3.4 PostgreSQL avec Ansible

Attendre environ 30 secondes après la création de la VM.

```bash
cd ansible
ansible dbservers -m ping            # doit répondre "pong"
ansible-playbook postgresql.yml      # doit finir avec failed=0
cd ..
```

### 3.5 Application

```bash
kubectl apply -f k8s-hybrid/
kubectl get pods -w              # attendre 6 pods "Running", puis Ctrl+C
kubectl get svc vote result      # ouvrir http://<EXTERNAL-IP> de vote et de result
```

### 3.6 Votes

```bash
kubectl delete job seed --ignore-not-found
kubectl apply -f k8s-only/seed/
kubectl get jobs                 # attendre "1/1"

cd ansible
ansible dbservers -b --become-user postgres -a "psql -d voting_db -c 'SELECT vote, COUNT(*) FROM votes GROUP BY vote;'"
cd ..
```

Si la page des résultats reste vide, vérifier l'IP interne (étape 3.3), puis :

```bash
kubectl apply -f k8s-hybrid/db.yaml
kubectl rollout restart deploy/result deploy/worker
```

### 3.7 Sauvegarde

```bash
cd ansible
ansible-playbook backup.yml      # fichier créé dans ansible/backups/
cd ..
```

---

## 4. Tout supprimer

À faire à la fin pour arrêter la facturation, dans cet ordre :

```bash
kubectl delete -f k8s-only/seed/ -f k8s-hybrid/ -f k8s-only/ --ignore-not-found
gcloud container clusters delete $CLUSTER --zone $ZONE
gcloud artifacts repositories delete voting-image --location=$REGION

# seulement si la partie 3 a été faite
gcloud compute instances delete db-1 --zone $ZONE
gcloud compute firewall-rules delete allow-postgres
```
