#!/bin/sh
# --file-prefix-map=OLD=NEW: a program names its source files under NEW wherever
# it can say a position of its own, and OLD is nowhere in it. The files the
# compiler opens, and the messages it writes, keep their real paths.
SPINEL=${SPINEL:-bin/spinel}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/spinel-prefixmap.XXXXXX") || exit 2
tmp=$(cd "$tmp" && pwd -P) || exit 2   # a required file is named by its real path
trap 'rm -rf "$tmp"' EXIT
ok=1
fail() { echo "file-prefix-map-test: FAIL ($1)"; ok=0; }

# build NAME OPTION...: src/NAME.rb to a program, its output in NAME.out and NAME.err
build() {
  name=$1; shift
  if "$SPINEL" -O0 "$@" "$tmp/src/$name.rb" -o "$tmp/$name" >"$tmp/$name.log" 2>&1; then
    "$tmp/$name" >"$tmp/$name.out" 2>"$tmp/$name.err"
    return 0   # a program may end with an exception
  else
    fail "$name.rb did not compile"; cat "$tmp/$name.log"; return 1
  fi
}
same() { cmp -s "$2" "$3" || { fail "$1"; diff "$2" "$3"; }; }
nowhere() { ! grep -qF "$tmp" "$1" || fail "$2 holds the directory it was built from"; }

mkdir -p "$tmp/src/lib" "$tmp/src/native" "$tmp/src/plugins" "$tmp/src/shared"
cat > "$tmp/src/lib/part.rb" <<'RB'
class Part
  attr_reader :size
  class_eval "def evaluated = __FILE__"
  def self.file = __FILE__
  def self.dir = __dir__
  def self.grumble = warn("the caller", uplevel: 1)
  def self.burst = raise("burst")
end
class Other
  def size = 1
end
RB
echo 'puts "loaded #{__FILE__}"' > "$tmp/src/plugins/one.rb"
cp "$tmp/src/plugins/one.rb" "$tmp/src/plugins/two.rb"
cat > "$tmp/src/main.rb" <<'RB'
require_relative "lib/part"
puts __FILE__, __dir__, __FILE__ == $0, $LOAD_PATH.first
puts Part.file, Part.dir, Part.new.evaluated
puts Part.method(:file).inspect
[Part.new, Other.new].each { |x| puts x.method(:size).inspect }   # an accessor's, and a def's
p Part.method(:dir).source_location, proc { 1 }.source_location
puts Thread.new { 1 }.inspect[%r{/\S+:\d+}], Fiber.new { 1 }.inspect[%r{/\S+:\d+}]
warn "here", uplevel: 0
[1].each { warn "in a block", uplevel: 1 }
Part.grumble
%w[one].each { |name| require_relative "plugins/#{name}" }
%w[two].each { |name| require "#{__dir__}/plugins/#{name}" }
begin
  require_relative "absent"
rescue LoadError => e
  puts e.message
end
RB
cat > "$tmp/main.want" <<'WANT'
/app/main.rb
/app
true
/app/shared
/app/lib/part.rb
/app/lib
(eval at /app/lib/part.rb:3)
#<Method: Part.file() /app/lib/part.rb:4>
#<Method: Part#size() /app/lib/part.rb:2>
#<Method: Other#size() /app/lib/part.rb:10>
["/app/lib/part.rb", 5]
["/app/main.rb", 6]
/app/main.rb:7
/app/main.rb:7
loaded /app/plugins/one.rb
loaded /app/plugins/two.rb
cannot load such file -- /app/absent
WANT
cat > "$tmp/main.warn" <<'WANT'
/app/main.rb:8: warning: here
/app/main.rb:9: warning: in a block
/app/main.rb:10: warning: the caller
WANT
map="--file-prefix-map=$tmp/src=/app"
if build main "$map" -I "$tmp/src/shared"; then
  same "the program's names" "$tmp/main.want" "$tmp/main.out"
  same "warn(uplevel:)" "$tmp/main.warn" "$tmp/main.err"
  nowhere "$tmp/main" "a program"
fi
"$SPINEL" "$map" -I "$tmp/src/shared" "$tmp/src/main.rb" -c -o "$tmp/main.c" >/dev/null 2>&1 || fail "main.rb: no C"
grep -q '^#line [0-9]* "/app/lib/part.rb"' "$tmp/main.c" || fail "#line does not name the new path"
nowhere "$tmp/main.c" "the C"

# a refusal that waits for run time; the flip-flop's names its file twice
cat > "$tmp/src/refused.rb" <<'RB'
def run(text) = eval(text)
begin
  run("1")
rescue NotImplementedError => e
  puts e.message[/\A\S+/]
end
begin
  (1..3).each { |i| puts i if (i == 1)..(i == 2) }
rescue NotImplementedError => e
  puts e.message[/\A\S+/], e.message[/\S+\z/]
end
RB
cat > "$tmp/refused.want" <<'WANT'
/app/refused.rb:1:
/app/refused.rb:8:
/app/refused.rb:8:31
WANT
if build refused "$map" --defer-refusals; then
  same "a refusal at run time" "$tmp/refused.want" "$tmp/refused.out"
  nowhere "$tmp/refused" "a program with refusals"
  grep -qF "spinel: $tmp/src/refused.rb:8: " "$tmp/refused.log" || fail "a refusal lost the real path"
fi

printf 'require_relative "lib/part"\nPart.burst\n' > "$tmp/src/burst.rb"
if build burst "$map" --debug --no-inline-hot; then
  grep -q '^/app/lib/part.rb:.*burst (RuntimeError)' "$tmp/burst.err" && grep -q 'from /app/burst.rb:' "$tmp/burst.err" ||
    { fail "a --debug backtrace"; cat "$tmp/burst.err"; }
fi

printf 'autoload :Late, File.join(__dir__, "lib/late")\nputs Late\n' > "$tmp/src/late.rb"
echo 'Late = __FILE__' > "$tmp/src/lib/late.rb"
if build late "$map"; then
  [ "$(cat "$tmp/late.out")" = /app/lib/late.rb ] || fail "an autoload"
  nowhere "$tmp/late" "a program with an autoload"
fi

# the path ffi_lib makes of __dir__ is the linker's
echo 'int twice(int n) { return n * 2; }' > "$tmp/src/native/twice.c"
cat > "$tmp/src/native.rb" <<'RB'
module Native
  ffi_lib File.expand_path("native/twice.o", __dir__)
  ffi_func :twice, [:int], :int
end
puts Native.twice(21)
RB
${CC:-cc} -c "$tmp/src/native/twice.c" -o "$tmp/src/native/twice.o" || fail "twice.c did not compile"
if build native "$map"; then
  [ "$(cat "$tmp/native.out")" = 42 ] || fail "ffi_lib with __dir__"
  nowhere "$tmp/native" "a program with an ffi_lib path"
fi

# which map: the last that matches
printf 'require_relative "lib/part"\nputs __FILE__, Part.file\n' > "$tmp/src/name.rb"
names() { build name "$@" && tr '\n' ' ' < "$tmp/name.out"; }
got=$(names "--file-prefix-map=$tmp=/all" "$map")
[ "$got" = "/app/name.rb /app/lib/part.rb " ] || fail "the last map did not win: $got"
got=$(names "$map" "--file-prefix-map=$tmp=/all")
[ "$got" = "/all/src/name.rb /all/src/lib/part.rb " ] || fail "the last map did not win: $got"

# a class header that clashes names the first definition's file, and Gem.find_files the files it finds
cat > "$tmp/src/clash.rb" <<'RB'
require_relative "lib/taken"
begin
  class Taken; end
rescue TypeError => e
  puts e.message
end
RB
printf 'Taken = 1\n' > "$tmp/src/lib/taken.rb"
if build clash "$map"; then
  grep -qxF "/app/lib/taken.rb:1: previous definition of Taken was here" "$tmp/clash.out" ||
    { fail "a class header's TypeError"; cat "$tmp/clash.out"; }
  nowhere "$tmp/clash" "a program with a class header that clashes"
fi
mkdir -p "$tmp/src/shared/plug"
echo 'puts "found #{__FILE__}"' > "$tmp/src/shared/plug/a.rb"
printf 'require "plug/a"\nputs Gem.find_files("plug/*.rb")\n' > "$tmp/src/found.rb"
if build found "$map" -I "$tmp/src/shared"; then
  printf 'found /app/shared/plug/a.rb\n/app/shared/plug/a.rb\n' > "$tmp/found.want"
  same "Gem.find_files" "$tmp/found.want" "$tmp/found.out"
  nowhere "$tmp/found" "a program with Gem.find_files"
fi

[ $ok = 1 ] && echo "file-prefix-map-test: pass"
[ $ok = 1 ]
