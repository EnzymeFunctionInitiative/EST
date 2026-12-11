
use strict;
use warnings;

use FindBin;
use File::Path qw(make_path remove_tree);
use Capture::Tiny qw(capture);
use MIME::Base64;

use lib "$FindBin::Bin/../lib";
use EFI::Exception qw(run_cli);
use EFI::ExitCodes qw(EX_OK EX_UNAVAILABLE EX_CANTCREAT EX_IOERR);
use EFI::Util::Colors;


my $imConvert = "convert";

run_cli(sub {
    my $testStatus = 0;
    my ($testOut, $testErr) = capture {
        $testStatus = system($imConvert, "-version");
    };

    if ($testStatus == -1 || $testStatus != 0) {
        EFI::Exception->throw(
            code    => EX_UNAVAILABLE,
            message => "Unable to generate SSN color palette: 'convert' command not found or failed; is ImageMagick installed?",
        );
    }

    my $imageDir = "$FindBin::Bin/../docs/source/pipelines/ssn_color_palette";
    my $pmRstFile = "$FindBin::Bin/../docs/source/lib/EFI/Util/Colors.pm.rst";
    my $listFile = "$imageDir/ssn_color_palette.html";

    exit(EX_OK) if -f $listFile;

    if (not -d $imageDir) {
        make_path($imageDir) or EFI::Exception->throw(
            code    => EX_CANTCREAT,
            message => "Unable to create SSN color palette directory '$imageDir': $!",
        );
    }


    my $colors = new EFI::Util::Colors;

    my $defaultColor = $colors->getDefaultColor();
    my $allColors = $colors->getAllColors();

    my $encData = getImageBase64($defaultColor);
    my $html = getImageHtml($encData, 0, $defaultColor, "Default color, $defaultColor");


    my $c = 1;

    foreach my $color (@$allColors) {
        my $encData = getImageBase64($color);
        $html .= getImageHtml($encData, $c, $color);
        $c++;
    }


    open my $fh, ">", $listFile or EFI::Exception->throw(
        code    => EX_CANTCREAT,
        message => "Unable to write to SSN color palette list file '$listFile': $!",
    );
    $fh->print(getHtmlStyle());
    $fh->print($html);
    close $fh;


    # Add the palette to the Perl module rst file
    if (-f $pmRstFile) {
        # Only add if it's not already there
        my $hasPalette = 0;
        open my $rfh, "<", $pmRstFile or EFI::Exception->throw(
            code    => EX_IOERR,
            message => "Unable to read '$pmRstFile': $!",
        );
        while (my $line = <$rfh>) {
            if ($line =~ /COLOR PALETTE/) {
                $hasPalette = 1;
                last;
            }
        }
        close $rfh;

        if (not $hasPalette) {
            open my $pfh, ">>", $pmRstFile or EFI::Exception->throw(
                code    => EX_CANTCREAT,
                message => "Unable to append to SSN color module '$pmRstFile': $!",
            );
            $pfh->print("\n\n\nCOLOR PALETTE\n-------------\n\n.. raw:: html\n    :file: ../../../pipelines/ssn_color_palette/ssn_color_palette.html\n\n");
            close $pfh;
        }
    }
});


sub getImageBase64 {
    my $color = shift;

    my @args = ("-size", "100x50", "xc:$color", "png:-");
    my $status = 0;
    my ($out, $err) = capture {
        $status = system($imConvert, @args);
    };

    if ($status == -1) {
        EFI::Exception->throw(
            code    => EX_UNAVAILABLE,
            message => "Failed to execute '$imConvert': $!",
        );
    }
    if ($status != 0 || $err) {
        EFI::Exception->throw(
            code    => EX_IOERR,
            message => "Unable to convert '$color' to image: " . ($err || "exit " . ($status >> 8)),
        );
    }

    chomp($out);

    my $encData = encode_base64($out);

    return $encData;
}


sub getImageHtml {
    my $encData = shift;
    my $c = shift;
    my $color = shift;
    my $label = shift || "$c, $color";
    my $html = <<HTML;
    <div class="group">
    <div><img alt="$color" src="data:image/png;base64,$encData" /></div>
    <div class="label">$label</div>
    </div>
HTML
    return $html;
}







sub getHtmlStyle {
    my $html = <<STYLE;
<style>
div.group {
    display: flex;
}
div.group div {
    display: flex;
    align-self: center;
    font-size: 15px;
}
.label {
    margin-left: 20px;
}
</style>
STYLE
    return $html;
}


sub getHtmlHeader {
    my $style = getHtmlStyle();
    my $html = <<HEADER;
<html>
<head>
<title>SSN Cluster Color Palette</title>
$style
</head>
<body>
HEADER
    return $html;
}


sub getHtmlFooter {
    my $html = <<FOOTER;
</body>
</html>
FOOTER
    return $html;
}





