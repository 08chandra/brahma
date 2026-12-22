#!/bin/zsh
# edit.sh OUT.png PROMPT_NAME IMAGE.png [MORE.png...]: changes one thing in a finished key frame and leaves every other pixel where it is (prompts/edit/PROMPT_NAME.txt + keep.txt). MODEL=… picks another model.
here=${0:A:h}; P=$here/prompts/edit; o=$1; n=$2; m=${MODEL:-seedream_5_5}; r=(); for x in ${@:3}; do r+=(--image-references $x); done; q=(--resolution 2k); [[ $m == gpt* ]] && q+=(--quality high)
$here/hf.sh $o $m --prompt "$(cat $P/$n.txt)

$(cat $P/keep.txt)" $r --aspect_ratio 9:16 $q
