#!/usr/bin/env python3
"""Run the background shader tests with a Linux engine built from the patched source: run-background-shaders.py GODOT OUT.

Needs a display (the caller starts a private headless one) and an EGL driver. Each run has its own user directory.
"""
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
PROJECT = HERE / 'background_shaders'
SETTING = 'rendering/gl_compatibility/background_shader_compilation/'
godot, out = Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve()
failed = []
# Each case needs its own hard link to the program (58 MB). The cache can be on another volume than OUT, so they all link to
# one copy in memory.
scratch = tempfile.TemporaryDirectory(prefix='couch-engine-test-', dir='/dev/shm' if os.access('/dev/shm', os.W_OK) else None)
program_copy = Path(scratch.name) / 'godot'
shutil.copy2(godot, program_copy)


def run(label, case, delay, enabled=True, home=None):
    data = out / 'data' / (home or label)
    data.mkdir(parents=True, exist_ok=True)
    project = Path(scratch.name) / 'projects' / label
    project.mkdir(parents=True, exist_ok=True)
    for name in ('main.gd', 'main.tscn', 'project.godot'):
        text = (PROJECT / name).read_text()
        if name == 'project.godot':
            text = text.replace('shader_compilation/enabled=true', f'shader_compilation/enabled={str(enabled).lower()}')
            text += f'gl_compatibility/background_shader_compilation/test_delay_msec={delay}\n'
        (project / name).write_text(text)
    (project / '.godot').mkdir(exist_ok=True)
    (project / '.godot/global_script_class_cache.cfg').write_text('list=[]\n')
    # A template refuses --path and looks for its project beside the executable.
    program = project / 'godot'
    os.link(program_copy, program)
    process = subprocess.Popen(
        [program, '--verbose', '--display-driver', 'x11', '--audio-driver', 'Dummy', *(['--fixed-fps', '60'] if case in ('particles', 'warmup', 'changes') else []), '--', case, out, str(delay if enabled else 0)],
        cwd=project, env={**os.environ, 'XDG_DATA_HOME': str(data)}, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    return label, process, enabled


def finish(job):
    label, process, enabled = job
    try:
        text = process.communicate(timeout=100)[0]
    except subprocess.TimeoutExpired:
        process.kill()
        text = process.communicate()[0] + '\nTIMEOUT'
    ended = time.time()
    if label == 'quit-held':
        quit_at = re.search(r'^  quit at ([0-9.]+)$', text, re.M)
        elapsed = ended - float(quit_at[1]) if quit_at else float('inf')
        text += f'\n  first: shutdown took {elapsed * 1000:.0f} ms\n'
        if not 0 <= elapsed < 0.35:
            text += '  FAIL shutdown did not finish promptly with a particle compile held back\n'
    if label in ('wave', 'wave-again', 'wave-mixed'):
        text += check_priority(label, text)
    (out / f'{label}.log').write_text(text)
    problems = [line for line in text.split('\n') if re.search(r'^\s*(FAIL |ERROR|SCRIPT ERROR|TIMEOUT)|GL ERROR|FAILED', line)]
    if ('Shader worker started.' in text) != enabled:
        problems.append('the worker ran although it is off' if not enabled else 'the worker did not start')
    if process.returncode:
        problems.append(f'exit {process.returncode}')
    print(f'== {label}: {"FAILED" if problems else "passed"}')
    print('\n'.join(line for line in text.split('\n') if re.match(r'  (ok  |FAIL|first)', line)))
    for line in problems[:12]:
        print('  !', line)
    if problems:
        failed.append(label)
    return text


def check_priority(label, text):
    # Millisecond fields are independently rounded down. A gap of 499 ms in the log can be 500 ms.
    jobs = [(name, kind, int(queued), int(waited)) for name, kind, queued, waited in re.findall(
        r'Shader worker: (\w+) (compiled|loaded) [^,]+, queued at (\d+) ms, waited (\d+) ms', text)]
    particles = [job for job in jobs if job[0] in ('ParticlesShaderGLES3', 'ParticlesCopyShaderGLES3')]
    items = [job for job in jobs if job[0] == 'CanvasShaderGLES3']
    compiled = [job for job in particles if job[1] == 'compiled']
    loaded = [job for job in particles if job[1] == 'loaded']
    ok = len(items) == 2 and len(particles) == 3
    detail = ''
    if label == 'wave':
        if ok:
            first, second = sorted(job[2] for job in items)
            first_compile = min((job[2] + job[3] for job in compiled), default=0)
            ok = len(compiled) == 3 and 200 <= second - first < 500 and first_compile - second >= 499
            detail = f'first particle compile {first_compile - second} ms after the second item request ({second - first} ms apart); '
    elif label == 'wave-again':
        ok = ok and len(loaded) == 3 and all(job[3] < 499 for job in loaded)
    elif label == 'wave-mixed':
        if ok and len(compiled) == 1 and len(loaded) == 2:
            miss = compiled[0]
            ok = all(job[2] >= miss[2] and job[3] < 499 and job[2] + job[3] < miss[2] + miss[3] for job in loaded)
        else:
            ok = False
    return f'\n  {"ok   " if ok else "FAIL "}{label}: {detail}{particles}, canvas requests {[job[2] for job in items]}\n'


out.mkdir(parents=True, exist_ok=True)
for group in (
    [('still-off', 'still', 0, False), ('still-on', 'still', 500), ('particles-off', 'particles', 0, False)],
    [('particles-on', 'particles', 300), ('once', 'once', 300), ('churn', 'churn', 5)],
    [('warmup-off', 'warmup', 0, False), ('warmup', 'warmup', 50), ('changes', 'changes', 200)],
    [('stale', 'stale', 300), ('slow', 'slow', 50), ('churn-slow', 'churn', 60)],
    [('order', 'order', 500)],
    [('wave', 'wave', 0)],
    [('wave-again', 'wave', 0, True, 'wave')],
    [('wave-mixed', 'mixed_cache', 0, True, 'wave')],
    [('quit-held', 'quit_held', 1500)],
    [('still-again', 'still', 0, True, 'still-on')],
    [('still-cut', 'still', 0, True, 'still-on')],
    [('still-damaged', 'still', 0, True, 'still-on')],
):
    if group[0][0] in ('still-cut', 'still-damaged'):
        # A program file that was cut, or whose content was overwritten, is compiled again.
        files = sorted((out / 'data/still-on').rglob('*.program'))
        for file in files:
            data = file.read_bytes()
            file.write_bytes(data[:len(data) // 2] if group[0][0] == 'still-cut' else data[:16] + bytes(len(data) - 16))
        if not files:
            failed.append('no program files')
    texts = {job[0]: finish(job) for job in [run(*entry) for entry in group]}
    pictures = [out / 'still-off.png', out / 'still-on.png']
    if 'still-off' in texts and (not all(p.exists() for p in pictures) or pictures[0].read_bytes() != pictures[1].read_bytes()):
        print('  ! the finished pictures differ')
        failed.append('pictures')
    for label in {'still-cut', 'still-damaged'} & texts.keys():
        lines = [line for line in texts[label].split('\n') if line.startswith('Shader worker: ')]
        if not any(' compiled ' in line for line in lines) or any(' loaded ' in line for line in lines):
            print('  ! a bad program file was used:', lines)
            failed.append(label)
    if 'still-again' in texts:
        # The program files of the first run are used.
        lines = [line for line in texts['still-again'].split('\n') if line.startswith('Shader worker: ')]
        if not lines or any(' compiled ' in line for line in lines):
            print('  ! the second start compiled again:', lines)
            failed.append('cache')
print('FAILED: ' + ', '.join(failed) if failed else 'All background shader tests passed.')
sys.exit(1 if failed else 0)
