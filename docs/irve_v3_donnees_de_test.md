# Données de test IRVE v3

Ce document décrit comment générer un petit jeu de données IRVE v3 (statique, dynamique, tarifs), conforme au
schéma `v3.0.0-alpha.1`, par exemple pour servir de modèle à un producteur en attendant le validateur v3.

## Générer les fichiers

Depuis la racine de l'umbrella :

```sh
mix compile
OPTS=(--seed 42 --stations 5 --networks 2 --now 2026-12-17)
mix run --no-start --no-compile scripts/irve/v3/generate-static.exs "${OPTS[@]}" > irve-statique.csv
mix run --no-start --no-compile scripts/irve/v3/generate-dynamic.exs "${OPTS[@]}" > irve-dynamique.csv
mix run --no-start --no-compile scripts/irve/v3/generate-tarifs.exs "${OPTS[@]}" > irve-tarifs.csv
```

- Les 3 scripts doivent recevoir **les mêmes options** : le dynamique et les tarifs sont dérivés du statique,
  regénéré à l'identique.
- `--seed` : même graine, mêmes fichiers.
- `--stations` / `--networks` : volume (5 stations sur 2 réseaux donnent 22 points de charge et 8 lignes de tarifs).
- `--now` : date de référence de toutes les dates générées.

Pièges :

- ne pas sourcer `.miniorc` dans ce shell : `Using MINIO for S3 storage !!!` part sur la sortie standard et se
  retrouve en tête du CSV ;
- compiler avant et lancer avec `--no-compile`, sinon `==> transport` peut aussi s'y retrouver.

Contrôle rapide : `head -1 irve-statique.csv` doit commencer par `nom_amenageur,`.

## Vérifier les fichiers

On valide les 3 fichiers ensemble avec le `datapackage.json` de [schema-irve](https://github.com/etalab/schema-irve),
qui porte les liens entre fichiers (le dynamique validé seul échoue sur les clés étrangères). Il faut un clone de
schema-irve et `frictionless` installé.

```sh
V=$(mktemp -d)
git -C ../schema-irve archive v3.0.0-alpha.1 datapackage.json statique dynamique tarifs | tar -x -C $V
cp irve-statique.csv $V/statique/exemple-valide-statique.csv
cp irve-dynamique.csv $V/dynamique/exemple-valide-dynamique.csv
cp irve-tarifs.csv $V/tarifs/exemple-valide-tarifs.csv
(cd $V && frictionless validate --trusted datapackage.json)
```

Résultat attendu : `VALID` pour `irve-statique`, `irve-tarifs` et `irve-dynamique`.

## Limites

- Schéma alpha : il peut encore changer, le jeu sera alors à regénérer.
- Frictionless ne vérifie pas tout : ni les `custom_checks`, ni le lien statique → tarifs (`tarif_ids`), ni
  certaines règles documentées (par exemple `nb_pdc` égal au nombre de lignes de la station).
- Le jeu ne contient que des données conformes : il montre une forme valide, pas les erreurs à éviter.
- Les identifiants sont fictifs. Les adresses proviennent d'un échantillon figé
  (`apps/transport/test/fixture/irve/mairie_addresses_sample.csv`, extrait de l'Annuaire de l'administration, DILA,
  Licence Ouverte) ; les coordonnées des stations sont décalées de 5 à 100 m du point d'adresse ; le nom de la station
  est tiré au hasard et ne correspond pas au lieu.
- Les formes de tarifs reprennent des cas réels (QualiCharge) traduits en v3, tirées uniformément : le jeu n'est pas
  représentatif des proportions réelles. Le suffixe `-v2` des tarifs successeurs est une convention interne, pas une
  règle du schéma.
- Les générateurs (`apps/transport/test/support/irve_v3_*`) sont des MVP, en grande partie écrits par IA.
