# Word lists

`en.txt` and `es.txt` hold one word per line with its count (`word<TAB>count`), most frequent first.

They are derived from [hermitdave/FrequencyWords](https://github.com/hermitdave/FrequencyWords) (`content/2018/<lang>/<lang>_50k.txt`, built from the OpenSubtitles 2018 corpus) by Hermit Dave, licensed [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/). These derived lists are distributed under the same licence.

Changes from the source, made by `tools/build_dict.py`:

- Kept only words of two or more letters from the language's alphabet.
- English contractions, which the source splits at the apostrophe, were rebuilt from the fragments' counts (`don't`, `I'm`, `can't`, ...).
- English words starting with "i'" are written "I'".

## Rebuild

1. Download `en_50k.txt` and `es_50k.txt` from `content/2018/en/` and `content/2018/es/` of the source repository.
2. Run `tools/build_dict.py en en_50k.txt dict/en.txt` and `tools/build_dict.py es es_50k.txt dict/es.txt`.
