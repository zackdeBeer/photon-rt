"""Remove preprocessor blocks whose opening line matches a regex.

mode 'drop': delete the whole #if...#endif (including #else branches)
mode 'else': delete the #if branch, keep the #else branch contents
"""
import re
import sys

BACKSLASH = chr(92)


def strip(text, start_re, mode='drop'):
    lines = text.split('\n')
    out, i, n_removed = [], 0, 0
    start = re.compile(start_re)
    while i < len(lines):
        if not start.search(lines[i]):
            out.append(lines[i])
            i += 1
            continue
        # skip continuation lines of the condition
        while lines[i].rstrip().endswith(BACKSLASH):
            i += 1
        i += 1
        depth, keep, kept = 1, False, []
        while depth:
            l = lines[i].strip()
            if re.match(r'#\s*if', l):
                depth += 1
            elif re.match(r'#\s*endif', l):
                depth -= 1
                if depth == 0:
                    i += 1
                    break
            elif depth == 1 and re.match(r'#\s*(else|elif)', l):
                keep = mode == 'else' and l.startswith('#else')
                i += 1
                continue
            if keep:
                kept.append(lines[i])
            i += 1
        out.extend(kept)
        n_removed += 1
    return '\n'.join(out), n_removed


if __name__ == '__main__':
    path, pattern = sys.argv[1], sys.argv[2]
    mode = sys.argv[3] if len(sys.argv) > 3 else 'drop'
    src = open(path, encoding='utf-8').read().replace('\r\n', '\n')
    res, n = strip(src, pattern, mode)
    if n == 0:
        sys.exit(f'no block matching {pattern!r} in {path}')
    open(path, 'w', encoding='utf-8', newline='\n').write(res)
    print(f'{path}: removed {n} block(s) matching {pattern!r}')
