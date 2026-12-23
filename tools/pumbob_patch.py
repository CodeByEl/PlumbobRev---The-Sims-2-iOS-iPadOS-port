#!/usr/bin/env python3
"""Confere as marcas do PlumbobRev, do card de controles e da ajuda de expansoes.

Esses blocos nasceram como injecoes neste script. Agora eles vivem em
ios/ios_launcher.m (com layout proprio), entao a etapa continua no workflow
apenas como verificacao: fontes antigas falham com uma mensagem clara e fontes
atualizadas passam sem alterar nada.
"""
import pathlib
import sys

files = [p for p in pathlib.Path(".").rglob("*")
         if p.suffix in (".m", ".mm") and "reference" not in p.parts
         and "@implementation Sims2LauncherViewController" in p.read_text("utf-8", "ignore")]
if len(files) != 1:
    sys.exit(f"Launcher nao encontrada (achei {len(files)} arquivos)")

path = files[0]
src = path.read_text("utf-8")

expected = {
    "nome PlumbobRev": "projLbl",
    "card de controles": "// Card 7: Controles",
    "ajuda de expansoes": "// Ajuda de expansoes",
    "assinatura na aba Inicio": '@"Made by CodeByEl"',
}
missing = [label for label, marker in expected.items() if marker not in src]
if missing:
    sys.exit(f"{path}: falta {', '.join(missing)}. Atualize ios/ios_launcher.m.")

print(f"PlumbobRev, controles e ajuda de expansoes presentes em {path}")
