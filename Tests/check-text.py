#!/usr/bin/env python3
"""检查界面文字有没有漏翻译。先 make build，再 make check-text。

编译器会列出代码里所有接上翻译的文字（*.stringsdata）。这里核对三件事：
1. 每一条在 Localizable.xcstrings 里都有英文，占位符一致；
2. 翻译文件里没有代码已经不用的文字；
3. 代码里没有直接写死、没接上翻译的中文（日志和线程名除外）。
"""
import glob, json, pathlib, re, sys

root = pathlib.Path(__file__).resolve().parent.parent
build = sys.argv[1] if len(sys.argv) > 1 else root / 'build'
catalog = json.loads((root / 'Toolbox/Resources/Localizable.xcstrings').read_text())['strings']
files = glob.glob(f'{build}/Build/Intermediates.noindex/**/*.stringsdata', recursive=True)
if not files: sys.exit('没有找到编译结果，请先运行 make build')

# 工程改过名时，编译目录里会留着旧的一份。同一个源文件只认最新的结果。
newest = {}
for file in sorted(files, key=lambda f: pathlib.Path(f).stat().st_mtime):
    data = json.loads(pathlib.Path(file).read_text())
    newest[data['source']] = data

used, lines = set(), {}
for data in newest.values():
    name = pathlib.Path(data['source']).name
    if not any(root.glob(f'*/**/{name}')): continue  # 已删除的源文件留下的旧结果
    for entry in (e for table in data['tables'].values() for e in table):
        used.add(entry['key'])
        lines.setdefault(name, set()).add(entry.get('location', {}).get('startingLine'))

problems = []
def marks(text): return sorted(re.sub(r'\d+\$', '', m) for m in re.findall(r'%(?:\d+\$)?(?:lld|@|d|%)', text))
def values(node):
    if 'stringUnit' in node: yield node['stringUnit']['value']
    for kind in node.get('variations', {}).values():
        for item in kind.values(): yield from values(item)
for key in sorted(used):
    english = list(values(catalog.get(key, {}).get('localizations', {}).get('en', {})))
    if not english: problems.append(f'没有英文：{key}')
    for text in english:
        if key != 'screenshot.folder' and marks(text) != marks(key): problems.append(f'占位符不一致：{key} → {text}')
problems += [f'代码里已经不用：{key}' for key in sorted(set(catalog) - used)]

literal = re.compile(r'"((?:[^"\\]|\\\((?:[^()"]|\([^()]*\))*\)|\\.)*)"')
for source in [*(root / 'Toolbox').rglob('*.swift'), *(root / 'PowerAgent').rglob('*.swift')]:
    for number, line in enumerate(source.read_text().split('\n'), 1):
        code = re.sub(r'(^|\s)//[^"]*$', '', line)
        if line.strip().startswith('//') or re.search(r'Log\.info\(|NSLog\(|thread\.name|不翻译', line): continue
        if any(re.search('[\u4e00-\u9fff]', m) for m in literal.findall(code)) \
                and number not in lines.get(source.name, ()) and 'localized:' not in code:
            problems.append(f'没接上翻译：{source.relative_to(root)}:{number} {line.strip()[:80]}')

print('\n'.join(problems) or f'{len(used)} 条界面文字都有英文')
sys.exit(bool(problems))
