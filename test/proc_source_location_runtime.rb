# Proc#source_location of a proc that reaches the read through a block
# parameter, a container, a copy or a method's result answers the file and
# line of the block that made it: the line of its `{` or `do`, not of the
# call that takes it. A proc no block made answers nil, and one a Method
# made answers the method's def.
def loc(pr)
  f, l = pr.source_location
  [File.basename(f), l]
end

def take(&b) = b
def take_args(*a, &b) = b

p loc(take { 1 })
p loc(take do
  2
end)
p loc(take_args(1,
  2) { 3 })

def via_param(&blk) = loc(blk)
p via_param { 4 }

def forward(&blk) = take(&blk)
p loc(forward { 5 })

kept = [take { 6 }, ->(x) { x }, proc { 7 }, Proc.new { 8 }, lambda { 9 }]
p kept.map { |pr| loc(pr) }

table = { a: take { 10 } }
p loc(table[:a])

orig = take { 11 }
p loc(orig.dup), loc(orig.clone)

def maybe(&b) = b&.source_location&.first&.then { |f| File.basename(f) }
p maybe { 12 }
p maybe

p take(&:upcase).source_location
p :upcase.to_proc.source_location

def target(x) = x
p loc(method(:target).to_proc)

line = __LINE__; mine = take { 13 }
p loc(mine)[1] == line

# a proc handed on with & is the same proc; a Method's, a Hash's and a
# curried one's are not the program's blocks
named = proc { 14 }
p loc(take(&named))
p loc(take(&method(:target)))
p take(&{ a: 1 }).source_location
p ->(a, b) { a }.curry.source_location

class Converts
  def to_proc = proc { 15 }
end
p loc(take(&Converts.new))
