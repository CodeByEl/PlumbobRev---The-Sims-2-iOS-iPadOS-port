#!/usr/bin/env python3
"""Adiciona o nome PlumbobRev e o card de controles na launcher."""
import pathlib, sys

files = [p for p in pathlib.Path(".").rglob("*")
         if p.suffix in (".m", ".mm") and "reference" not in p.parts
         and "@implementation Sims2LauncherViewController" in p.read_text("utf-8", "ignore")]
if len(files) != 1:
    sys.exit(f"Launcher nao encontrada (achei {len(files)} arquivos)")
path = files[0]
src = path.read_text("utf-8")

def swap(old, new):
    global src
    if src.count(old) != 1:
        sys.exit(f"Trecho nao encontrado: {old}")
    src = src.replace(old, new)

NAME = r'''[root addArrangedSubview:titleLbl];
    UILabel *projLbl = [[UILabel alloc] init];
    projLbl.text = @"PlumbobRev";
    projLbl.font = [UIFont systemFontOfSize:17 weight:UIFontWeightBold];
    projLbl.textColor = UIColor.systemGreenColor;
    projLbl.textAlignment = NSTextAlignmentCenter;
    [root addArrangedSubview:projLbl];'''

CARD = r'''// Card 7: Controles (aba Ajustes)
    UILabel *ctrl = [[UILabel alloc] init];
    ctrl.text = L(
        @"TOQUE\n1 toque: clicar\nArrastar: mover a câmera\nSegurar e arrastar: usar ferramentas\n2 dedos arrastando: mover a câmera\nPinça: zoom\nGirar 2 dedos: girar a câmera\nToque rápido com 2 dedos: clique direito\n3 dedos: girar ou inclinar\n\nMOUSE E TRACKPAD\nClique esquerdo e direito\nBotão do meio: girar e inclinar\nRolagem: zoom\n\nTECLADO\nLetras e números: digitar\nEnter: confirmar\nBackspace: apagar texto",
        @"TOUCH\n1 tap: click\nDrag: move camera\nHold and drag: use tools\n2-finger drag: move camera\nPinch: zoom\n2-finger twist: rotate camera\n2-finger quick tap: right click\n3 fingers: rotate or tilt\n\nMOUSE AND TRACKPAD\nLeft and right click\nMiddle button: rotate and tilt\nScroll: zoom\n\nKEYBOARD\nLetters and numbers: typing\nEnter: confirm\nBackspace: delete text",
        @"TÁCTIL\n1 toque: clic\nArrastrar: mover la cámara\nMantener y arrastrar: herramientas\nArrastrar 2 dedos: mover la cámara\nPellizcar: zoom\nGirar 2 dedos: girar la cámara\nToque rápido con 2 dedos: clic derecho\n3 dedos: girar o inclinar\n\nRATÓN Y TRACKPAD\nClic izquierdo y derecho\nBotón central: girar e inclinar\nDesplazar: zoom\n\nTECLADO\nLetras y números: escribir\nEnter: confirmar\nRetroceso: borrar texto");
    ctrl.font = [UIFont systemFontOfSize:13];
    ctrl.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.85];
    ctrl.numberOfLines = 0;
    [root addArrangedSubview:[self makeCard:L(@"CONTROLES", @"CONTROLS", @"CONTROLES") content:@[ctrl]]];

    '''

if "projLbl" not in src:
    swap("[root addArrangedSubview:titleLbl];", NAME)
if "// Card 7: Controles" not in src:
    mark = "NSMutableArray<UIView *> *cards = [NSMutableArray array];"
    swap(mark, CARD + mark)
if "{0, 2, 1, 3, 5, 5, 4, 2}" not in src:
    swap("{0, 2, 1, 3, 5, 5, 4}", "{0, 2, 1, 3, 5, 5, 4, 2}")
    swap("i < 7;", "i < 8;")
HELP = r'''// Ajuda de expansoes
    UILabel *packHelp = [[UILabel alloc] init];
    packHelp.text = L(
        @"COMO INSTALAR\n1. No app Arquivos, coloque a pasta TSData dentro de uma pasta com o código da expansão (ex.: EP1).\n2. Segure a pasta EP1 e toque em Comprimir.\n3. Toque em Importar expansão (.zip) e escolha o arquivo.\n\nO ZIP DEVE FICAR ASSIM\nEP1.zip\n   EP1\n      TSData\n\nCódigos: EP1 a EP8, SP1, SP2 e SP4 a SP8.\nVárias de uma vez: selecione as pastas juntas e comprima.\nUse .zip (não .rar), sem outro zip dentro.\nSe o arquivo tiver um ícone de nuvem, baixe antes.\nUse os arquivos da sua própria cópia do jogo.",
        @"HOW TO INSTALL\n1. In the Files app, put the TSData folder inside a folder named with the pack code (e.g. EP1).\n2. Long-press the EP1 folder and tap Compress.\n3. Tap Import expansion (.zip) and pick the file.\n\nTHE ZIP MUST LOOK LIKE THIS\nEP1.zip\n   EP1\n      TSData\n\nCodes: EP1 to EP8, SP1, SP2 and SP4 to SP8.\nSeveral at once: select the folders together and compress.\nUse .zip (not .rar), with no zip inside.\nIf the file shows a cloud icon, download it first.\nUse files from your own copy of the game.",
        @"CÓMO INSTALAR\n1. En la app Archivos, pon la carpeta TSData dentro de una carpeta con el código de la expansión (ej.: EP1).\n2. Mantén pulsada la carpeta EP1 y toca Comprimir.\n3. Toca Importar expansión (.zip) y elige el archivo.\n\nEL ZIP DEBE QUEDAR ASÍ\nEP1.zip\n   EP1\n      TSData\n\nCódigos: EP1 a EP8, SP1, SP2 y SP4 a SP8.\nVarias a la vez: selecciona las carpetas juntas y comprime.\nUsa .zip (no .rar), sin otro zip dentro.\nSi el archivo muestra una nube, descárgalo antes.\nUsa los archivos de tu propia copia del juego.");
    packHelp.font = [UIFont systemFontOfSize:12];
    packHelp.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.80];
    packHelp.numberOfLines = 0;
    [expViews insertObject:packHelp atIndex:0];
    '''

if "// Ajuda de expansoes" not in src:
    mark = '[root addArrangedSubview:[self makeCard:L(@"EXPANSÕES E COLEÇÕES"'
    swap(mark, HELP + mark)
path.write_text(src, "utf-8")
print("PlumbobRev aplicado em", path)
