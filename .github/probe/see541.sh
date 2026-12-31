#!/usr/bin/env bash
# #541: a self-closed tag must not take the text below it out of the file. Usage: see541.sh VERSION
set -u; v="$1"; tag=541; . "$(dirname "$0")/steps.sh"; DOC=text
E=(k:cmd+right "T: word" w:1 save full)
page() { TEXT="Top line\n\n$1\n\nMiddle words\n\nLast\n"; }
echo "##### The issue's example, and the two tags it hadn't tried"
for t in '<iframe src="about:blank" />' '<textarea />' '<title />'; do page "$t"
  run "$t, typing above it" "Top line" pic:opened "${E[@]}" "is:Top line=>Top line word" reopen pagehas:Middle pagehas:Last
  run "$t, typing below it" "Middle words" "${E[@]}" "is:Middle words=>Middle words word"
  run "$t, typing at the end" "Last" "${E[@]}" "is:Last=>Last word"
  run "$t, typed then undone" "Top line" k:cmd+right "T: word" w:1 k:cmd+z w:1 save same
done
echo "##### Other tags written the same way"
for t in '<script />' '<style />' '<select />' '<video />' '<div />' '<template />' '<table>' '<a name="x"/>' '<!-- open'; do page "$t"
  run "$t, typing above it" "Top line" pic:opened "${E[@]}" "is:Top line=>Top line word"
done
echo "##### Ordinary HTML, as before"
for t in '<iframe src="about:blank"></iframe>' '<p align="center">Mid <b>bold</b> &amp; more</p>' '<details><summary>More</summary>Inside</details>' '<br />'; do page "$t"
  run "$t, typing above it" "Top line" pic:opened "${E[@]}" "is:Top line=>Top line word"
done
echo "##### Headings with braces, and tags over several lines"
for t in '## The {name} option\n\nSee [docs](y).' '<textarea\n  rows="3"\n    cols="2"\n/>' '- a\n\n  <textarea />\n\n  In the list' '<style>\n  a {\n    b: c;\n  }\n</style>'; do page "$t"
  run "$t, typing above it" "Top line" pic:opened "${E[@]}" "is:Top line=>Top line word"
done
echo "##### Source mode"; SRC=1
for t in '<iframe src="about:blank" />' '<textarea />' '<title />'; do page "$t"
  run "$t, typing above it" "Top line" "${E[@]}" "is:Top line=>Top line word"
done
finish
