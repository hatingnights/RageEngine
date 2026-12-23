#!/usr/bin/env python3
"""Fails when a colour is written anywhere but in betterControls/ragetheme.pas.

Looked for, in the Pascal units and form files of RageEngine:
  * colour constants (clRed, clBtnShadow ...) and RGB values ($00BBGGRR, RGBToColor, RGB())
  * in forms, properties that fix a colour

clWindow, clWindowText, clBtnFace, clBtnText, clHighlight and clBtnBorder are allowed in units that
use betterControls after Graphics: there they are the theme's colours, not the system's.

EXCEPTIONS lists what keeps its own colours, with the reason. The list only ever gets shorter.
Usage: python tools/check_theme.py [repository root]
"""
import os
import re
import sys

ROOT = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(__file__), '..'))
SOURCES = os.path.join(ROOT, 'RageEngine')
SKIP_DIRS = {'lib', 'bin', 'backup', 'tutorial'}   # the tutorials are programs of their own
THEME = 'betterControls/ragetheme.pas'

COLOURS = ('Black Maroon Green Olive Navy Purple Teal Gray Silver Red Lime Yellow Blue Fuchsia Aqua White '
           'MoneyGreen SkyBlue Cream MedGray LtGray DkGray ScrollBar Background ActiveCaption InactiveCaption '
           'Menu Window WindowFrame MenuText WindowText CaptionText ActiveBorder InactiveBorder AppWorkspace '
           'Highlight HighlightText BtnFace BtnShadow GrayText BtnText InactiveCaptionText BtnHighlight '
           '3DDkShadow 3DLight InfoText InfoBk HotLight GradientActiveCaption GradientInactiveCaption Form '
           'MenuHighlight MenuBar BtnBorder').split()
ALIASES = {'clwindow', 'clwindowtext', 'clbtnface', 'clbtntext', 'clhighlight', 'clbtnborder'}

# content that is the person's or a script's, drawing into pictures, and units outside this work
EXCEPTIONS = {
    # what a cheat table or a script draws is its author's choice
    'formdesignerunit.pas': 'form designer: colours of the form being designed',
    'textrender.pas': 'text drawn into images for tables and overlays',
    'betterControls/cecustombutton.pas': 'custom button of trainers; its colours are properties',
    'jvdesign/jvdesignutils.pas': 'form designer handles',
    'jvdesign/jvdesignimp.pas': 'form designer handles',
    'jvdesign/jvtypes.pas': 'form designer types',
    'd3dhookUnit.pas': 'pictures uploaded into the game (Direct3D overlay)',
    'frmD3DTrainerGeneratorOptionsUnit.pas': 'preview of the Direct3D trainer',
    'frmD3DTrainerGeneratorOptionsUnit.lfm': 'preview of the Direct3D trainer',
    'frmSaveSnapshotsUnit.pas': 'transparency key of captured images',
    'frmsnapshothandlerUnit.pas': 'transparency key of captured images',
    'frmMemoryViewExUnit.pas': 'graphic memory view: pixels of the target',
    'frmMemoryViewExUnit.lfm': 'graphic memory view: pixels of the target',
    'OpenSave.pas': 'signature picture of a signed table, drawn on white',
    'diagramtypes.pas': 'defaults of diagrams made by scripts',
    'ExtraTrainerComponents.pas': 'controls of trainers; their colours are properties',
    'diagramlink.pas': 'diagrams made by scripts',
    'MemoryRecordUnit.pas': 'the default colour of a table entry is compared when tables are saved',
    'frmDriverLoadedUnit.pas': 'a deliberately flashing message',
    'unixporthelper.pas': 'macOS only',
}

# units that are in the tree but not compiled into the program
NOT_COMPILED = {
    'olddebugger.pas', 'frmAttachProcess.pas',
}

colour_word = re.compile(r'\bcl(%s)\b' % '|'.join(COLOURS), re.IGNORECASE)
hex_colour = re.compile(r'\$(?:00)?[0-9a-fA-F]{6}\b')
colour_context = re.compile(r'colou?r|brush|pen\b|font|gradient|foreground|background', re.IGNORECASE)
rgb_call = re.compile(r'\b(RGBToColor|RGB)\s*\(', re.IGNORECASE)
form_colour = re.compile(r'^\s*(?:[\w.]+\.)?((?!Parent)\w*Color)\s*=\s*(\S+)', re.IGNORECASE)


def strip_pascal(text):
    """Removes comments and string literals, keeping the line structure."""
    out = []
    i, n = 0, len(text)
    while i < n:
        two = text[i:i + 2]
        if two == '//':
            j = text.find('\n', i)
            i = n if j < 0 else j
        elif text[i] == '{' and not text.startswith('{$', i):
            j = text.find('}', i)
            j = n if j < 0 else j + 1
            out.append('\n' * text.count('\n', i, j))
            i = j
        elif two == '(*':
            j = text.find('*)', i)
            j = n if j < 0 else j + 2
            out.append('\n' * text.count('\n', i, j))
            i = j
        elif text[i] == "'":
            j = i + 1
            while j < n and text[j] not in "'\n":
                j += 1
            out.append("''")
            i = j + 1
        else:
            out.append(text[i])
            i += 1
    return ''.join(out)


def aliases_are_themed(code):
    """True when betterControls is named after Graphics in the uses clauses, so it wins."""
    order = []
    for clause in re.finditer(r'\buses\b(.*?);', code, re.IGNORECASE | re.DOTALL):
        order += [w.lower() for w in re.findall(r'\b(graphics|bettercontrols)\b', clause.group(1), re.IGNORECASE)]
    return bool(order) and order[-1] == 'bettercontrols'


def check_pascal(path, text):
    code = strip_pascal(text)
    # betterControls declares the themed aliases itself
    themed = path.replace(os.sep, '/').endswith('betterControls/bettercontrols.pas') or aliases_are_themed(code)
    for number, line in enumerate(code.split('\n'), 1):
        if re.match(r'\s*cl\w+\s*:\s*TColor\s*=\s*graphics\.cl\w+;', line):
            continue
        for match in colour_word.finditer(line):
            name = match.group(0).lower()
            if name in ALIASES and themed:
                continue
            yield number, match.group(0)
        if rgb_call.search(line) and not re.search(r'\bfunction\b', line, re.IGNORECASE):
            yield number, rgb_call.search(line).group(1) + '()'
        if colour_context.search(line):
            for match in hex_colour.finditer(line):
                yield number, match.group(0)


def check_form(path, text):
    cls = ''
    for number, line in enumerate(text.split('\n'), 1):
        opened = re.match(r'\s*(?:object|inherited|inline)\s+\w+\s*:\s*(\w+)', line)
        if opened:
            cls = opened.group(1)
        match = form_colour.match(line)
        # a colour dialog's starting value and a colour box's "default" entry are data, not looks
        if match and cls != 'TColorDialog' and match.group(1) != 'DefaultColorColor' \
                and match.group(2).strip() not in ('clDefault', 'clNone'):
            yield number, '%s = %s' % (match.group(1), match.group(2).strip())


def units_in_project():
    """Pascal files the project compiles: the program, its .lpi units and whatever they use."""
    by_name = {}
    for folder, dirs, files in os.walk(SOURCES):
        dirs[:] = [d for d in dirs if d.lower() not in SKIP_DIRS]
        for name in files:
            stem, ext = os.path.splitext(name)
            if ext.lower() in ('.pas', '.pp', '.lpr'):
                by_name.setdefault(stem.lower(), os.path.join(folder, name))
    seen, queue = set(), ['cheatengine']
    while queue:
        stem = queue.pop()
        if stem in seen or stem not in by_name:
            continue
        seen.add(stem)
        with open(by_name[stem], encoding='latin-1') as handle:
            code = strip_pascal(handle.read())
        for clause in re.finditer(r'\buses\b(.*?);', code, re.IGNORECASE | re.DOTALL):
            body = re.sub(r'\{\$[^}]*\}', ' ', clause.group(1))
            body = re.sub(r"\bin\s+''", ' ', body)
            queue += [w.strip().lower() for w in body.split(',') if w.strip()
                      for w in [w.split()[-1]]]
    return [by_name[s] for s in seen]


def main():
    units = units_in_project()
    if len(units) < 100:
        print('check_theme: only %d units found, the project was not read' % len(units))
        return 1
    files = list(units)
    for unit in units:
        form = os.path.splitext(unit)[0] + '.lfm'
        if os.path.exists(form):
            files.append(form)
    problems, excused = [], set()
    for path in sorted(files):
        relative = os.path.relpath(path, SOURCES).replace(os.sep, '/')
        if relative == THEME:
            continue
        with open(path, encoding='latin-1') as handle:
            text = handle.read().replace('\r\n', '\n')
        check = check_form if path.lower().endswith('.lfm') else check_pascal
        found = list(check(path, text))
        if not found:
            continue
        if relative in EXCEPTIONS:
            excused.add(relative)
            continue
        problems += ['%s:%d: %s' % (relative, number, what) for number, what in found]
    for line in problems:
        print(line)
    for name in sorted(set(EXCEPTIONS) - excused):
        print('note: exception no longer needed: %s' % name)
    if problems:
        print('check_theme: %d colour(s) written outside %s' % (len(problems), THEME))
        return 1
    print('check_theme: ok (%d files, %d excused)' % (len(files), len(excused)))
    return 0


if __name__ == '__main__':
    sys.exit(main())
