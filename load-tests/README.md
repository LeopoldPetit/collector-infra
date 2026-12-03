# Tests de charge — k6

[Scénario](articles.js) de lecture du catalogue et de soumission d'articles. **Ne pas lancer en production** : les POST créent des données et des messages réels, et le script désactive la vérification TLS.

## Scénario actuel

| Mesure                     | `GET /articles`                           | `POST /articles` |
| -------------------------- | ----------------------------------------- | ---------------- |
| Utilisateurs virtuels max. | 20                                        | 5                |
| Durée, en parallèle        | 30 s de montée + 1 min + 20 s de descente | Idem             |
| Seuil p95                  | < 500 ms                                  | < 800 ms         |
| Seuil d'échecs HTTP        | < 1 %                                     | < 1 %            |
| Check métier               | HTTP 200                                  | HTTP 201         |

`setup()` obtient un jeton Keycloak par password grant pour un seul vendeur ; aucun renouvellement n'est prévu. Les checks HTTP sont affichés, mais **aucun seuil k6 n'est défini sur les checks**. Le test ne mesure pas la fin de la modération ni la capacité de traitement de la file.

Le code API actuel ajoute pagination et limitation de débit : 120 GET/min/IP et 10 POST/min/vendeur sur les branches examinées. Avec une IP et un vendeur uniques, ce scénario peut produire des **429** ; la mesure historique ci-dessous ne s'applique donc pas aux versions actuelles.

## Préparation et exécution

1. Utiliser uniquement un environnement de test isolé, des données et comptes de test, et convenir de la procédure de nettoyage.
2. Identifier commits, images, ressources, nombre de réplicas et configuration de l'API réellement déployée.
3. Vérifier l'accès aux URLs API et Keycloak, le client et le password grant de test. Adapter le scénario au débit cible : modéliser les 429 attendus séparément des erreurs et utiliser des comptes/IP distincts uniquement si cela correspond à l'usage étudié.
4. Prévoir un seuil explicite pour les checks métier et vérifier que le worker traite la file. Le script fourni ne le fait pas automatiquement.

Prérequis : k6, API et Keycloak accessibles ; le contexte Kubernetes par défaut ne doit pas être supposé être un cluster de test.

```sh
# Exemple pour un Ingress Minikube déjà configuré ; dans un terminal dédié.
kubectl -n ingress-nginx port-forward svc/ingress-nginx-controller 8443:443
```

```sh
# Depuis la racine du dépôt, sur un environnement de test uniquement.
k6 run load-tests/articles.js
```

Variables facultatives : `API_URL`, `KC_URL`, `LOAD_USER`, `LOAD_PASSWORD`. Les URLs par défaut sont `https://api.localhost:8443` et `https://keycloak.localhost:8443`, avec les comptes de démonstration. Ne pas enregistrer de secrets réels dans le dépôt ou les résultats. Ces URLs ne correspondent pas aux values GKE actuelles.

Conserver pour chaque exécution : date, version k6, commits et images, configuration et ressources, durée et VU, données et comptes de test, commandes, seuils, latences p95, débit, statuts HTTP, checks, taille des réponses, taille de file et résultat de la modération. Analyser les refus attendus et les erreurs inattendues séparément.

## Résultat historique — 16 octobre 2026

Exécution déclarée sur un poste de développement avec Minikube et Ingress, **avant pagination et limitation de débit**.

| Métrique        | GET /articles | POST /articles |
| --------------- | ------------- | -------------- |
| Requêtes        | 7 442         | 1 730          |
| Échecs HTTP     | 0 %           | 0 %            |
| Latence moyenne | 229,9 ms      | 252,0 ms       |
| Médiane         | 239,9 ms      | 211,8 ms       |
| p90             | 428,9 ms      | 564,2 ms       |
| p95             | 466,0 ms      | 679,0 ms       |
| Latence max.    | 986 ms        | 1,11 s         |

Résultat global rapporté : 9 173 requêtes, environ 83 req/s, checks réussis ; 2,7 Go reçus et environ 360 Ko par GET. Le worker était arrêté et les messages s'accumulaient dans la file. Une seule exécution, sur la même machine pour k6 et le cluster : elle ne démontre ni une capacité de production ni la disponibilité sous panne. Les rapports bruts et les versions exactes des images restent à retrouver.
