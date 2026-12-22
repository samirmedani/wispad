#!/usr/bin/env python3
"""Mesure la voix sur ce Mac : mots faux, et attente entre la touche relâchée et le texte collé.

  scripts/voice-bench.py                              60 dictées en français, à la vitesse de la parole (12 min)
  scripts/voice-bench.py --model cohere-2-nano        avec le modèle rapide
  scripts/voice-bench.py --language de,es --files     plusieurs langues, fichier par fichier, sans attendre la parole
  scripts/voice-bench.py --noise 10                   dans le bruit, 10 dB sous la voix
  scripts/voice-bench.py --softer 25                  la même voix 25 dB plus bas : un chuchotement, un micro réglé trop bas

Les phrases viennent de FLEURS (Google, CC BY 4.0) : des personnes qui lisent, texte exact fourni. Elles traversent la
vraie app, du micro simulé au collage, sans rien afficher ni envoyer. Tout reste dans build/voice-bench.
"""
import argparse, csv, json, os, re, struct, subprocess, sys, tarfile, unicodedata, urllib.request, wave
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
WORK = ROOT / "build/voice-bench"
# Révision figée : les mêmes phrases d'une année sur l'autre.
FLEURS = "https://huggingface.co/datasets/google/fleurs/resolve/70bb2e84b976b7e960aa89f1c648e09c59f894dd/data"
LANGUAGES = {"fr": "fr_fr", "en": "en_us", "de": "de_de", "es": "es_419", "it": "it_it", "pt": "pt_br", "nl": "nl_nl",
             "pl": "pl_pl", "el": "el_gr", "ar": "ar_eg", "zh": "cmn_hans_cn", "ja": "ja_jp", "ko": "ko_kr", "vi": "vi_vn"}
# Ces langues ne séparent pas leurs mots par des espaces : on y compte les caractères.
BY_CHARACTER = {"zh", "ja"}


def clips(language, count):
    """Les premières phrases de l'archive, une seule fois chacune, sans chiffre : « vingt » et « 20 » sont justes tous les deux."""
    folder = WORK / "clips" / language
    index = folder / "index.json"
    known = json.loads(index.read_text()) if index.exists() else []
    if len(known) >= count:
        return known[:count]
    folder.mkdir(parents=True, exist_ok=True)
    config = LANGUAGES[language]
    print(f"{language} : téléchargement des phrases…", flush=True)
    with urllib.request.urlopen(f"{FLEURS}/{config}/test.tsv") as answer:
        rows = csv.reader(answer.read().decode().splitlines(), delimiter="\t", quoting=csv.QUOTE_NONE)
        texts = {row[1]: (row[0], row[2]) for row in rows}
    known, seen = [], set()
    # Lue au fil de l'eau : seul le début de l'archive est téléchargé.
    with urllib.request.urlopen(f"{FLEURS}/{config}/audio/test.tar.gz") as answer:
        with tarfile.open(fileobj=answer, mode="r|gz") as archive:
            for entry in archive:
                name = os.path.basename(entry.name)
                if name not in texts or not entry.isfile():
                    continue
                sentence, text = texts[name]
                if sentence in seen or re.search(r"\d", text):
                    continue
                seen.add(sentence)
                raw, sound = folder / ("brut-" + name), folder / name
                raw.write_bytes(archive.extractfile(entry).read())
                subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", raw, sound], check=True)
                raw.unlink()
                seconds = trim(sound)
                known.append({"id": Path(name).stem, "audio": str(sound), "text": text, "seconds": seconds})
                if len(known) == count:
                    break
    index.write_text(json.dumps(known, ensure_ascii=False, indent=1))
    return known


def trim(path):
    """Coupe les silences aux deux bouts : seule compte l'attente après le dernier mot."""
    with wave.open(str(path)) as file:
        data = file.readframes(file.getnframes())
    samples = struct.unpack(f"<{len(data) // 2}h", data)
    levels = [sum(x * x for x in samples[i:i + 320]) for i in range(0, len(samples) - 320, 320)]
    loud = [i for i, level in enumerate(levels) if level > max(levels) * 0.0025]
    kept = samples[loud[0] * 320:(loud[-1] + 1) * 320]
    with wave.open(str(path), "wb") as file:
        file.setparams((1, 2, 16_000, 0, "NONE", None))
        file.writeframes(struct.pack(f"<{len(kept)}h", *kept))
    return round(len(kept) / 16_000, 2)


def words(text, language):
    text = unicodedata.normalize("NFKC", text).lower().replace("œ", "oe").replace("æ", "ae").replace("ß", "ss")
    if language in ("ar", "el"):
        # Signes de vocalisation et accents, souvent omis à l'écrit.
        text = "".join(c for c in unicodedata.normalize("NFD", text) if not unicodedata.combining(c))
    text = "".join(c if c.isalnum() or unicodedata.combining(c) else " " for c in text)
    return list(text.replace(" ", "")) if language in BY_CHARACTER else text.split()


def distance(expected, heard):
    row = list(range(len(heard) + 1))
    for i, a in enumerate(expected, 1):
        above, row = row, [i]
        for j, b in enumerate(heard, 1):
            row.append(min(above[j] + 1, row[-1] + 1, above[j - 1] + (a != b)))
    return row[-1]


def measure(language, options):
    chosen = clips(language, options.clips)
    label = "-".join([language, options.model, "fichiers" if options.files else "dictees"] + ([f"bruit{options.noise:g}"] if options.noise else [])
                     + ([f"bas{options.softer:g}"] if options.softer else []))
    plan, results = WORK / f"{label}.plan.json", WORK / f"{label}.jsonl"
    # Un dossier par modèle : l'app efface celui qui ne sert plus.
    models = options.models / options.model
    models.mkdir(parents=True, exist_ok=True)
    plan.write_text(json.dumps({"model": options.model, "models": str(models), "language": language, "live": not options.files,
                                "noise": options.noise, "softer": options.softer, "results": str(results), "clips": [{"id": c["id"], "audio": c["audio"]} for c in chosen]}))
    run = subprocess.run(["swift", "test", "--filter", "VoiceBenchTests"], cwd=ROOT, env={**os.environ, "WISPAD_VOICE_BENCH": str(plan)},
                         stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if run.returncode:
        sys.exit("\n".join(line for line in run.stdout.splitlines() if "error" in line or "✘" in line)[-4000:])
    return report(label, language, chosen, results)


def report(label, language, chosen, results):
    heard = {line["id"]: line for line in map(json.loads, results.read_text().splitlines())}
    errors = total = perfect = compared = 0
    for clip in chosen:
        line = heard[clip["id"]]
        if re.search(r"\d", line["heard"]):
            continue
        expected, got = words(clip["text"], language), words(line["heard"], language)
        errors, total, compared = errors + distance(expected, got), total + len(expected), compared + 1
        perfect += expected == got
    waits = sorted(line["wait"] for line in heard.values())
    at = lambda share: waits[min(len(waits) - 1, int(len(waits) * share))]
    summary = {"mesure": label, "phrases": compared, "secondes": round(sum(c["seconds"] for c in chosen)), "erreur": round(100 * errors / total, 2),
               "sans faute": round(100 * perfect / compared), "attente": {"p50": at(0.5), "p90": at(0.9), "max": waits[-1]}}
    unit = "caractères" if language in BY_CHARACTER else "mots"
    print(f"{label:36} {compared:4} phrases   {summary['erreur']:5.2f} % de {unit} faux   {summary['sans faute']:3} % sans faute   "
          f"attente {at(0.5)} ms (1 sur 2), {at(0.9)} ms (9 sur 10)", flush=True)
    return summary


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--language", default="fr", help="codes séparés par des virgules, ou « all »")
    parser.add_argument("--clips", type=int, default=60)
    parser.add_argument("--model", default="cohere-2", choices=["cohere-2", "cohere-2-nano"])
    parser.add_argument("--models", type=Path, default=WORK / "models", help="dossier des modèles ; ce qui manque y est téléchargé")
    parser.add_argument("--files", action="store_true", help="enregistrements d'un bloc, sans la vitesse de la parole")
    parser.add_argument("--noise", type=float, help="bruit rose, en décibels sous la voix")
    parser.add_argument("--softer", type=float, help="voix plus basse, en décibels")
    options = parser.parse_args()
    chosen = list(LANGUAGES) if options.language == "all" else options.language.split(",")
    if unknown := set(chosen) - set(LANGUAGES):
        parser.error("langue inconnue : " + ", ".join(sorted(unknown)))
    summaries = [measure(language, options) for language in chosen]
    with (WORK / "bilan.jsonl").open("a") as file:
        file.writelines(json.dumps(s, ensure_ascii=False) + "\n" for s in summaries)


if __name__ == "__main__":
    main()
