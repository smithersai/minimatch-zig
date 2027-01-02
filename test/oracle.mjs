import { Minimatch, escape } from 'minimatch'
import { writeFileSync } from 'node:fs'
const patterns = [
  '', 'a', 'a/', 'a/**', 'a/**/', 'a/**/b', '/a', 'a/b', 'a/*', '*', '**', '**/*', '**/**/b',
  '*.ts', '**/*.ts', '**/*.test.{ts,tsx}', '**/*.{ts,zig}', 'src/**/+(a|b).{ts,zig}',
  'src/+(a|b)/*.ts', 'src/@(a|b)/*.ts', 'src/!(test)/*.ts', 'src/**/!(*.test).ts',
  'src/[a-z].ts', 'src/?.ts', 'src/**/a[12].ts', 'foo{01..03}.zig', 'packages/*/',
  'src/*/index.ts', '**/.*', '.*/**/*.ts', 'a//b', 'a/../b', '#file', '!a', '!!a', '!**/b',
  '**/test/**', 'file[[:digit:]].ts', './a', 'a/**/../x','[.]x', '[.]*','[.]','[.]1','[.][.]','[.]?','[.]a*','[.]a[0-9]', 'a/**/..', 'a/**/.', 'a/..', '**/', 'a/*.ts/**', 'a/**/**/b', 'a/*/../b', 'a/./b', 'a/../../b', 'a{b}', 'a{b,c}','**/.github/**',
  'assets/💡.svg', 'src/{a,b}/**', '.github/workflows/*.yml', 'lib/{α,β}/*.zig',
  ...['src/a[1].ts','docs/a[1].md','!a','#file','a*b','a?b','a(b)'].map(s=>escape(s))
]
const paths=['','a','a/','a/b','b','a//b','a/b/','a/b/c','a/.','a/..','a/.c/b','a/b/c/b','.', '..','./a',
 './b','/a','//a','test','test/','test/src/a.ts','src/a.ts','src/.a.ts','a/../b','x','.x','#file','!a',
 '.github/workflows/ci.yml','src/a[1].ts','docs/a[1].md','src/a1.ts','docs/a1.md','a*b','a?b','a(b)',
 'src/test/e.ts','file1.ts','filea.ts','src/.hidden/ab.ts','src/dir/a.test.ts','src/ab/index.ts','src/a/index.ts',
 'src/a/hello.zig','src/a/','src/A.ts','src/a.zig','src/b/z/index.ts','src/test/thing.test.tsx','src/💡.ts',
 'lib/α/abc.zig','lib/β/.zig','assets/💡.svg','foo01.zig','foo02.zig','foo03.zig','foo3.zig',
 'packages/pkg/','packages/pkg','pkg/.cache/index.ts','.cache/spec.ts','src/a.test.ts','demo/A.TS','README.md','.1','.a1','a/.a1','a/./b','a{b}','ab','ac']
// A valid class can be followed by unmatched opening brackets. Exercise
// those literal suffixes both directly and after expanding a directory.
patterns.push('src/[ab][[?.ts', '{src,lib}/[ab][[?.ts', 'src/' + '['.repeat(256))
paths.push('src/a[[x.ts', 'lib/b[[y.ts', 'src/c[[x.ts', 'src/a[x.ts', 'src/' + '['.repeat(256))
// Test the interaction of pattern normalization, globstar and basename mode.
patterns.push('**/../x', 'a/**/**/../x', 'a/**/../../x', 'a/**/../', '**/..', 'a/../b/..')
paths.push('/', 'a/x', 'a/q/../x', 'a/q/x', 'pkg/x', 'a/../x')
const rows=[]
for (const noglobstar of [false,true])
for (const dot of [false,true]) for(const matchBase of [false,true]) for (const nocase of [false,true]) {
  for(const pattern of patterns){
    const m = new Minimatch(pattern, {dot, matchBase, nocase, noglobstar, platform:'linux'})
    rows.push(JSON.stringify({pattern,dot,match_base:matchBase,nocase,noglobstar,expected:paths.map(file=>m.match(file))}))
  }
}
writeFileSync(new URL('vectors.jsonl',import.meta.url),[JSON.stringify(paths),...rows].join('\n'))
console.log(rows.length*paths.length,'reference matches')
