# Collector.shop — infrastructure du prototype

Compose, Kubernetes/Helm, CI/CD, sécurité et observabilité du parcours « soumettre un article → modération → catalogue public ».

> **Prototype, pas prêt pour la production.** La migration vers les projets `collector-project-stg` et `collector-project-prod` est en cours : images et versions de secrets restent à publier, et la CI ainsi que le parcours métier doivent être validés. Keycloak utilise le mode développement et des comptes de démonstration.

## Architecture

### Déploiement Kubernetes configuré

```mermaid
flowchart LR
    U["Visiteur / vendeur"]
    subgraph Edge["Entrée HTTPS"]
        ING["Ingress NGINX<br/>TLS via cert-manager"]
    end
    subgraph K8S["GKE partagé — namespace par environnement"]
        FE["Frontend React"]
        API["API catalogue<br/>NestJS / Prisma"]
        KC["Keycloak<br/>OIDC"]
        MQ["RabbitMQ<br/>files persistantes"]
        WK["Worker NestJS<br/>modération"]
        JOB["Init container API<br/>Prisma migrate deploy"]
        SEC["Secrets Kubernetes"]
    end
    DB[("PostgreSQL externe<br/>Cloud SQL attendu")]
    GSM["GCP Secret Manager"]
    ESO["External Secrets Operator<br/>Workload Identity"]

    U -->|HTTPS| ING
    ING --> FE
    ING --> API
    ING --> KC
    FE -->|HTTPS API / OIDC PKCE| ING
    API -->|JWKS| KC
    API -->|SQL| DB
    KC -->|SQL| DB
    API -->|article.submitted| MQ
    MQ --> WK
    WK -->|résultat| MQ
    MQ --> API
    JOB -->|migration SQL| DB
    GSM --> ESO --> SEC
    SEC -.-> API
    SEC -.-> WK
    SEC -.-> KC
    SEC -.-> MQ
    SEC -.-> JOB
```

- Les [values](charts/values-catalog-api.yaml) et les [overlays](k8s/environments/) ciblent deux environnements : `collector-stg` et `collector-prod`, dans un cluster situé dans le projet de production. Cet hébergement partagé ne garantit pas une isolation forte.
- Le registre est dans `collector-project-stg` ; chaque projet dispose de sa propre instance Cloud SQL et de ses propres secrets. Les ressources cloud, IAM et Workload Identity sont des **prérequis externes**, non provisionnés par ce dépôt.
- La migration copie le schéma depuis l'image API et installe Prisma 5.22.0 depuis npm dans un init container au démarrage : accès réseau et registre nécessaires.
- Les fichiers Kubernetes de ce dépôt ne constituent pas une configuration Minikube prête à déployer : ils visent GCP, Secret Manager, Cloud SQL et des hôtes publics. Compose est le socle local documenté ci-dessous.

### Observabilité configurée

```mermaid
flowchart LR
    ING["Ingress NGINX<br/>métriques :10254"]
    SM["Service + ServiceMonitor"]
    PROM["Prometheus"]
    POD["Logs des pods"]
    PT["Promtail"]
    LOKI["Loki<br/>filesystem, 1 réplica"]
    GRAF["Grafana<br/>dashboard Collector"]
    PROM -->|scrape| SM --> ING
    POD --> PT --> LOKI
    GRAF -->|requêtes| PROM
    GRAF -->|requêtes| LOKI
```

Le [dashboard](charts/monitoring/dashboards/collector-shop.json) utilise les métriques Ingress et les logs, pas des métriques natives API/worker. Ses requêtes Loki ciblent le namespace `default`, tandis que les manifests GKE utilisent `collector` : les adapter et vérifier les labels avant démonstration. La configuration Grafana vise `grafana.localhost` et l'émetteur auto-signé ; elle n'est pas directement adaptée aux hôtes GKE. Alertmanager et les règles par défaut sont désactivés.

### CI et promotion

```mermaid
flowchart TD
    PR["PR ou push main<br/>API / worker / frontend"] --> CI["Workflow réutilisable infra @main"]
    CI --> LINT["Lint"]
    CI --> TEST["Tests + couverture"]
    CI --> AUD["npm audit production<br/>high et critical"]
    CI --> SCAN["Build amd64 → Trivy<br/>HIGH / CRITICAL, ignore-unfixed"]
    TEST --> SONAR["SonarCloud + quality gate"]
    LINT --> QUALITY["Check qualité requis"]
    TEST --> QUALITY
    AUD --> QUALITY
    SONAR --> QUALITY
    QUALITY --> PUB["Publication staging<br/>push main uniquement"]
    SCAN --> PUB
    QUALITY --> CHECKCI["Check build / scan / publication requis"]
    SCAN --> CHECKCI
    PUB --> CHECKCI
    REL["Release publiée"] --> ENV["Environnement GitHub prod"]
    ENV --> CHECK["Vérifier commit ancêtre de main<br/>et image du SHA présente"]
    CHECK --> TAG["Tags prod et version<br/>sur le digest existant"]
    PUB --> STG["Soumission Helm staging<br/>par digest"]
    TAG --> DEP["Soumission Helm production<br/>par le même digest"]
```

Les services appellent le workflow infra **sur `main`** ; les changements infra ne sont effectifs qu'après fusion. Lint, tests, audit et build/scan s'exécutent en parallèle. SonarCloud utilise la couverture produite par les tests ; son quality gate, l'audit, le lint et le scan doivent tous réussir avant la publication. Les deux checks existants restent obligatoires et synthétisent les résultats, y compris sur les PR où aucune image n'est publiée.

Après fusion de ce changement dans infra, déclencher un nouveau run sur une PR de
chaque service (API, worker et frontend), puis remplacer dans les protections de
leur branche `main` les contrôles requis :

| Ancien nom | Nouveau nom |
| --- | --- |
| `lint-test-scan-build / Lint, tests et couverture` | `lint-test-scan-build / Synthèse des contrôles qualité` |
| `lint-test-scan-build / Build, scan Trivy et publication` | `lint-test-scan-build / Synthèse build, scan et publication` |

Une personne autorisée à modifier les protections doit effectuer cette migration ;
les PR peuvent rester bloquées tant que les anciens noms sont requis.

L'analyse SonarCloud est désactivée si l'appelant ne fournit pas de clé de projet ; les trois services en fournissent une.

Les installations npm ignorent les scripts de cycle de vie. Si le projet définit `prisma:generate`, ce script est exécuté explicitement pour le lint, les tests et SonarCloud ; les autres scripts d'installation ne sont pas exécutés. L'audit npm utilise le lockfile sans installer les dépendances.

Sur un push `main`, l'image amd64 scannée est transférée entre les jobs, vérifiée puis publiée sans reconstruction sous les tags SHA et `staging`. Ce transfert et les installations npm supplémentaires consomment du temps et des ressources. Les vulnérabilités sans correctif sont ignorées ; le scan ne prouve pas l'absence de CVE.

Les workflows soumettent les déploiements par digest, sans attendre la disponibilité des pods : le cluster peut être arrêté hors horaires. La réussite du job ne prouve donc pas que le service fonctionne. Les environnements `prod` requièrent une approbation, avec contournement administrateur autorisé. Vérifier les runs et les artefacts pour chaque changement.

## Contenu

| Chemin                                                                                                                                                    | Contenu                                                           |
| --------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------- |
| [docker-compose.yml](docker-compose.yml), [.env.example](.env.example)                                                                                    | Dépendances locales : PostgreSQL, RabbitMQ, Keycloak, Vault dev   |
| [realm/](realm/)                                                                                                                                          | Realm, rôles, clients et comptes de démonstration Keycloak        |
| [charts/collector-service/](charts/collector-service/)                                                                                                    | Chart générique : Deployment, Service, Ingress, migration         |
| [charts/values-catalog-api.yaml](charts/values-catalog-api.yaml), [frontend](charts/values-frontend.yaml), [worker](charts/values-moderation-worker.yaml) | Values GCP par service                                            |
| [k8s/deps/](k8s/deps/), [k8s/external-secrets/](k8s/external-secrets/), [k8s/cert-manager/](k8s/cert-manager/)                                            | Dépendances, injection de secrets et émetteurs TLS                |
| [charts/monitoring/](charts/monitoring/), [k8s/monitoring/](k8s/monitoring/)                                                                              | Prometheus, Grafana, Loki, Promtail et ServiceMonitor             |
| [.github/workflows/](.github/workflows/)                                                                                                                  | Validation infra et workflows réutilisables de build et promotion |
| [load-tests/](load-tests/)                                                                                                                                | Scénario k6 et résultat historique                                |

## Démarrage local : dépendances uniquement

Prérequis : Docker et Docker Compose. Les services applicatifs sont démarrés séparément dans leurs dépôts.

```sh
cp .env.example .env
docker compose up -d
docker compose ps
```

| Service    | Accès local                                        | Persistance                           |
| ---------- | -------------------------------------------------- | ------------------------------------- |
| PostgreSQL | `localhost:5432`                                   | Volume Compose `postgres_data`        |
| RabbitMQ   | `localhost:5672`, console `http://localhost:15672` | Pas de volume dans Compose            |
| Keycloak   | `http://localhost:8080`                            | Mode dev ; realm importé au démarrage |
| Vault      | `http://localhost:8200`                            | Mode dev non persistant               |

Les identifiants par défaut et comptes du realm sont des exemples **réservés au développement**. Le realm versionné contient des URI de redirection GCP, à adapter pour le frontend local. Vault n'est pas connecté aux applications par ce Compose.

## Contrôles avant commit

Installer Python 3 et [pipx](https://pipx.pypa.io/stable/installation/), puis,
à la racine de ce clone :

```bash
pipx install pre-commit  # une seule fois
pre-commit install
pre-commit run --all-files  # contrôle manuel facultatif
```

Le hook contrôle automatiquement les fichiers indexés et bloque le commit en
cas d'échec. Si un contrôle corrige un fichier, vérifier la correction,
l'indexer avec `git add` et relancer le commit. Installer le hook dans chaque
clone. Il vérifie les espaces, fins de fichier et de ligne, la syntaxe YAML,
la taille des fichiers, les marqueurs de conflit et les clés privées ; il ne
remplace pas les validations Helm, les tests ou la CI. Les templates Helm sont
exclus de la vérification YAML car ils ne sont pas du YAML avant rendu.

## Déploiement GKE : prérequis et procédure

Le cluster zonal `collector-cluster` se trouve dans `collector-project-prod`, zone `europe-west1-b`. Le contexte est `gke_collector-project-prod_europe-west1-b_collector-cluster`. Les commandes ci-dessous modifient ce cluster : vérifier le contexte et les droits avant intervention.

Les contrôleurs cert-manager 1.21.3, ingress-nginx 4.15.1 et External Secrets Operator 2.14.0 ainsi que les identités IAM et les deux instances Cloud SQL sont des prérequis déjà provisionnés hors de ce dépôt. Les overlays [staging](k8s/environments/stg/) et [production](k8s/environments/prod/) configurent chacun un `SecretStore` dans son namespace. Ne pas appliquer directement l'ancien [ClusterSecretStore](k8s/external-secrets/cluster-secret-store.yaml) ni l'ancien [manifest Keycloak](k8s/deps/keycloak.yaml), qui visent une autre infrastructure.

Le registre commun est `europe-west1-docker.pkg.dev/collector-project-stg/collector`. Les images `staging` sont publiées sur `main` ; une release approuvée retague le digest en `prod` sans reconstruction. Les URLs frontend sont injectées au démarrage par les values Helm : elles sont publiques et ne doivent contenir aucun secret.

Le compte CI dispose du rôle `roles/artifactregistry.writer` sur ce registre ainsi que de la permission `artifactregistry.tags.delete`, accordée par un rôle personnalisé limité au registre. Cette permission supplémentaire est nécessaire à `gcloud artifacts docker tags add` pour déplacer un tag existant.

Les comptes de déploiement Workload Identity sont autorisés pour les sujets OIDC immuables des trois dépôts et l'environnement GitHub correspondant (`staging` ou `prod`). Une modification du format des sujets OIDC ou un changement de dépôt nécessite d'adapter ces autorisations IAM.

### Initialisation des bases et des secrets

Dans **chacun** des projets, sur l'instance `collector-db`, créer deux utilisateurs PostgreSQL intégrés, `catalog` et `keycloak`, avec des mots de passe distincts. Les bases `catalog` et `keycloak` existent déjà. Via Cloud SQL Studio ou une connexion administrateur sécurisée par Cloud SQL Auth Proxy, attribuer respectivement les bases aux utilisateurs afin qu'ils puissent créer leurs schémas :

```sql
ALTER DATABASE catalog OWNER TO catalog;
ALTER DATABASE keycloak OWNER TO keycloak;
```

Dans Secret Manager, ajouter une version **activée** à chacun des secrets ci-dessous, séparément dans chaque projet. Saisir les valeurs dans la console sécurisée, jamais dans le dépôt, le chat ou une commande shell. Utiliser des mots de passe différents entre environnements. Le mot de passe de l'utilisateur `catalog` doit être encodé en pourcentage dans l'URL PostgreSQL ; celui de RabbitMQ doit l'être dans l'URL AMQP.

| Secret | Valeur |
| --- | --- |
| `catalog-database-url` | `postgresql://catalog:<mot-de-passe-encodé>@127.0.0.1:5432/catalog?schema=public` |
| `rabbitmq-url` | `amqp://collector:<mot-de-passe-encodé>@rabbitmq:5672` ; même mot de passe que `rabbitmq-password` |
| `keycloak-admin-password` | Mot de passe administrateur Keycloak |
| `keycloak-db-password` | Mot de passe PostgreSQL de l'utilisateur `keycloak` |
| `rabbitmq-password` | Mot de passe de l'utilisateur RabbitMQ `collector` |
| `keycloak-catalog-client-secret` | Secret du client Keycloak catalogue |
| `keycloak-seller-password` | Mot de passe du compte de démonstration vendeur |
| `keycloak-buyer-password` | Mot de passe du compte de démonstration acheteur |

RabbitMQ conserve ses utilisateurs dans son volume : changer le secret seul ne modifie pas un utilisateur déjà créé. L'import Keycloak n'actualise pas non plus un realm existant ; une rotation nécessite une procédure coordonnée.

Après création des secrets et publication des images, contrôler les ressources de chaque namespace. Les proxies SQL utilisent `127.0.0.1:5432` pour PostgreSQL et une sonde HTTP distincte ; l'identité Kubernetes `cloud-sql` est liée à une identité du projet de la base correspondante. Les tâches Cloud Scheduler mettent le pool GKE et les instances SQL en marche de 8 h 30 à 16 h 30 du lundi au vendredi, heure de Paris ; le stockage, l'IP et d'autres ressources restent facturables en dehors de ces heures. Surveiller les coûts manuellement : aucun plafond automatique n'est garanti.

### Contrôles après déploiement

```sh
context=gke_collector-project-prod_europe-west1-b_collector-cluster
for ns in collector-stg collector-prod; do
  kubectl --context="$context" -n "$ns" get deployments,pods,services,ingress
  kubectl --context="$context" -n "$ns" get externalsecrets,certificates
  kubectl --context="$context" -n "$ns" rollout status deployment/collector-catalog-api
  kubectl --context="$context" -n "$ns" rollout status deployment/collector-frontend
  kubectl --context="$context" -n "$ns" rollout status deployment/collector-moderation-worker
done
```

Ces contrôles ne prouvent pas à eux seuls la disponibilité métier. Vérifier HTTPS et certificat, puis tester la connexion vendeur, soumission, modération acceptée/rejetée et catalogue public. Ne pas afficher les valeurs des secrets dans les journaux ou la soutenance.

## Observabilité : profil Minikube

Profil allégé prévu pour un cluster de test avec Ingress et cert-manager ; il nécessite les charts et images accessibles, et suffisamment de ressources.

```sh
kubectl create namespace monitoring --dry-run=client -o yaml | kubectl apply -f -
# Créer au préalable le Secret grafana-admin dans monitoring avec les clés
# admin-user et admin-password, sans versionner les valeurs.
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo add grafana https://grafana.github.io/helm-charts
helm repo update
helm upgrade --install kps prometheus-community/kube-prometheus-stack --version 92.9.0 \
  -n monitoring -f charts/monitoring/kube-prometheus-stack-values.yaml --wait
helm upgrade --install loki grafana/loki --version 7.3.0 \
  -n monitoring -f charts/monitoring/loki-values.yaml --wait
helm upgrade --install promtail grafana/promtail --version 6.17.1 \
  -n monitoring -f charts/monitoring/promtail-values.yaml --wait
kubectl apply -f k8s/monitoring/ingress-nginx-metrics.yaml
kubectl -n monitoring create configmap collector-shop-dashboard \
  --from-file=collector-shop.json=charts/monitoring/dashboards/collector-shop.json \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl -n monitoring label configmap collector-shop-dashboard grafana_dashboard=1 --overwrite
```

Pour l'addon Ingress Minikube, activer les métriques du contrôleur (`--enable-metrics=true`) si elles ne le sont pas. Confirmer le ServiceMonitor, les cibles Prometheus, les datasources, les labels Loki et les panneaux ; une installation de chart ne démontre pas à elle seule une collecte fonctionnelle. Promtail doit être remplacé par un agent maintenu pour un usage durable.

## Validation et consignes d'évaluation

Validation statique effectuée localement le 2 décembre 2026 sur `590b7db` :

```sh
docker compose --env-file .env.example -f docker-compose.yml config --quiet
helm lint charts/collector-service
helm template catalog-api charts/collector-service -f charts/values-catalog-api.yaml >/dev/null
helm template frontend charts/collector-service -f charts/values-frontend.yaml >/dev/null
helm template moderation-worker charts/collector-service -f charts/values-moderation-worker.yaml >/dev/null
k6 inspect load-tests/articles.js
```

Résultat : commandes réussies ; Helm signale seulement l'absence facultative d'icône. Cela ne teste ni les pods, ni la migration, ni la CI distante, ni la charge.

| Exigence liée à l'infra                  | État vérifié / reste à démontrer                                                                                                                                                                                       |
| ---------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Orchestration ou cloud                   | Helm/Kubernetes et configuration GKE présents ; exécution effective sur environnement managé à prouver.                                                                                                                |
| HTTPS, authentification, scan            | Ingress/cert-manager, Keycloak et Trivy configurés ; certificat, flux, rapports et autorisations effectifs à vérifier.                                                                                                 |
| Pipeline et au moins deux types de tests | Workflows présents ; vérifier les runs des commits retenus et les preuves de tests unitaires et d'intégration dans les dépôts applicatifs. Le déploiement CI en préproduction n'est pas obligatoire pour l'évaluation. |
| Observabilité                            | Prometheus/Grafana/Loki configurés ; montrer au moins une collecte réelle et corriger le namespace du dashboard.                                                                                                       |
| Montée en charge                         | Script et [mesure historique](load-tests/README.md) ; adapter le scénario aux limites actuelles et lancer la démonstration sur un environnement de test.                                                               |
| Expérimentation                          | Protocole dans [collector-docs](https://github.com/LeopoldPetit/collector-docs/blob/main/docs/04-protocole-experimentation.md) ; conserver environnement, étapes, résultats, difficultés et limites reproductibles.    |
| Quatre indicateurs et remédiation        | [Indicateurs](https://github.com/LeopoldPetit/collector-docs/blob/main/docs/01-indicateurs-qualite-iso25010.md) et revue dans `collector-docs` : actualiser les rapports de tests, Sonar, scans et charge.             |

## Écarts prioritaires avant production

1. Passer Keycloak en mode production, retirer comptes et flux de démonstration, gérer les secrets et leur rotation ; limiter les accès et contrôler TLS.
2. Garantir la livraison des messages (outbox, acquittements après traitement, retries, DLQ et idempotence) et sécuriser la lecture des articles non publiés.
3. Ajouter probes, ressources et contextes de sécurité, NetworkPolicy, alertes, sauvegardes/restauration testées, disponibilité et stratégie de montée en charge. RabbitMQ et Loki sont mono-répliques.
4. Vérifier la traçabilité du scan jusqu'à l'artefact publié et traiter aussi les CVE sans correctif ; valider les quality gates avant publication/promotion.
5. Remplacer les hôtes, IP, tags et dépendances propres à l'environnement de test par une configuration par environnement ; vérifier les ressources cloud et leur coût.

Les critères métier, compétences/formation et présentation dépassent ce dépôt : voir les [livrables transverses](https://github.com/LeopoldPetit/collector-docs).
