use v5.12.0;
use warnings;

use File::Spec::Functions ':ALL';
use Encode ();
use File::Temp qw(tempdir);

use Test::More;
use Test::Fatal;

use Email::Stuffer;

# A filename with a non-ASCII character in it.  GH#48 reported that attaching
# one printed two warnings naming Stuffer.pm, and that the umlaut came out
# mangled; the report's own script passes the name as an argument, so the
# name arrives as bytes with no utf8 flag, which is what the filesystem gives.
#
# The file names are written as bytes, not as literals: a literal in this file
# would have the utf8 flag on, and attach_file would be handed characters
# instead, which is the other path and was already right.

sub with_file {
  my ($name, @attach_args) = @_;

  my $dir = tempdir(CLEANUP => 1);
  my $path = catfile($dir, $name);

  # The name is bytes, and the filesystem's own encoding is whatever the
  # locale says.  A name that the locale can't encode can't be made at all,
  # so it is encoded here and the path is what's opened.  That the bytes
  # attach_file then sees are these bytes is a fact about the host, and the
  # tests that assert on bytes are written to hold either way.
  my $openable = defined $path && do {
    my $fh;
    open $fh, '+>', $path and do { close $fh; 1 }
  };
  unless ($openable) {
    my $encoded = Encode::encode('UTF-8', $name, Encode::FB_CROAK);
    $path = catfile($dir, $encoded);
  }

  my $fh;
  open $fh, '+>', $path or die "opening $path: $!";
  print $fh "%PDF-1.4\n";
  close $fh or die "closing $path: $!";

  my @warnings;
  local $SIG{__WARN__} = sub { push @warnings, $_[0] };

  my $stuffer = Email::Stuffer->from('t@example.com')
    ->to('r@example.com')
    ->subject('T')
    ->text_body('b');

  my $error = exception { $stuffer->attach_file($path, @attach_args) };

  return ($stuffer, \@warnings, $error);
}

sub cd_of {
  my ($stuffer) = @_;
  my @parts = $stuffer->email->parts;
  return $parts[-1]->header('Content-Disposition');
}

# An ASCII file name is unaffected: it was never broken, and the header for it
# is a plain quoted-or-unquoted parameter.
{
  my ($stuffer, $warnings) = with_file('ascii.pdf');
  is( $warnings->[@$warnings - 1] // '', '', 'an ASCII file name warns of nothing' );
  is( cd_of($stuffer), 'inline; filename=ascii.pdf',
      'an ASCII file name is attached by name' );
}

# A space in the name, which is the case that needs a quoted string.
{
  my ($stuffer, $warnings) = with_file('a b.pdf');
  is( $warnings->[@$warnings - 1] // '', '', 'a file name with a space warns of nothing' );
  is( cd_of($stuffer), 'inline; filename="a b.pdf"',
      'a file name with a space is quoted' );
}

# The case GH#48 is about.  An umlaut, as two bytes, is a character in UTF-8:
# the extended parameter says %C3%9C, and the fallback that older readers use
# is the unidecoded "U", not "Aoe" or a run of underscores.
{
  my ($stuffer, $warnings) = with_file("w\x{c3}\x{9c}.pdf");
  is( scalar @$warnings, 0,
      'a file name in UTF-8 warns of nothing' )
    or diag explain [ map { chomp; $_ } @$warnings ];
  is( cd_of($stuffer),
      q{inline; filename*=UTF-8''w%C3%9C.pdf; filename=wU.pdf},
      'a UTF-8 file name is sent as UTF-8, and falls back to its unidecode' );
}

# And the same, read back: the header a reader parses must be the file's name.
# Email::MIME's filename() hands back characters, as the extended parameter
# decodes them, so what is compared here is the name as one character.
{
  my ($stuffer) = with_file("w\x{c3}\x{9c}.pdf");
  my $message = Email::MIME->new( $stuffer->email->as_string );
  my @parts   = $message->parts;
  my $name    = $parts[-1]->filename;
  ok( utf8::is_utf8($name), 'the file name read back is characters, not bytes' );
  is( $name, "w\x{dc}.pdf",
      'the file name reads back as the name it was attached with' );
}

# More than one non-ASCII character, and one that unidecode has no answer for.
{
  my ($stuffer, $warnings) = with_file("a\x{c3}\x{a4}\x{c3}\xb6b.pdf");
  is( scalar @$warnings, 0, 'a file name with two umlauts warns of nothing' )
    or diag explain [ map { chomp; $_ } @$warnings ];
  is( cd_of($stuffer),
      q{inline; filename*=UTF-8''a%C3%A4%C3%B6b.pdf; filename=aaob.pdf},
      'two umlauts are sent as UTF-8, and fall back to unidecode of each' );
}

# Bytes that are not UTF-8 at all are left as they came.  Decoding them would
# be a guess about the filesystem's encoding, and this doesn't guess.  What
# they come out as depends on that guess, so only the part that doesn't depend
# on it is asserted here: the byte is not left in the header, and the name is
# not lost.
{
  my ($stuffer, $warnings) = with_file("w\x{fc}.pdf");
  is( scalar @$warnings, 0, 'a file name that isn\'t UTF-8 warns of nothing' )
    or diag explain [ map { chomp; $_ } @$warnings ];
  my $cd = cd_of($stuffer);
  unlike( $cd, qr/\xfc/, 'a byte that isn\'t UTF-8 isn\'t put in the header raw' );
  like( $cd, qr/filename=/, 'a file name that isn\'t UTF-8 still has a name' );
}

# The file's own name is what's attached, unless the caller says otherwise.
{
  my ($stuffer, $warnings) = with_file(
    "w\x{c3}\x{9c}.pdf", filename => 'test_attachment.pdf',
  );
  is( scalar @$warnings, 0, 'an explicit filename warns of nothing' );
  is( cd_of($stuffer), 'inline; filename=test_attachment.pdf',
      'an explicit filename is used instead of the file\'s own' );
}

# And a name that isn't there at all still croaks, as it always did.
{
  my $error = exception {
    Email::Stuffer->from('t@example.com')->to('r@example.com')
      ->subject('T')->text_body('b')->attach_file('no such \x{c3}\x{9c} file');
  };
  like( $error, qr/No such file/, 'a file name that isn\'t there still croaks' );
}

done_testing;
