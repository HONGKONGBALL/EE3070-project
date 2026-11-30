# 开发流程

每一处改动都按这三步走。

## 1. 提交前检查（本机）

```bash
python -m pip install -e ".[web,pi,vision,camera-v2,asr,sensevoice,assistant,test]" ruff
python -m ruff check --select E9,F63,F7,F82 pi pico tools tests   # 语法错误和未定义的名字
python -m pytest -q                                              # 全部单元测试
```

两条都通过再提交。macOS 上 `vosk` 没有对应版本的安装包，把 `asr` 和 `assistant` 两项换成单独装 `vosk` 即可。

## 2. 开 PR，等 CI

推到自己的分支，开一个指向 `main` 的 PR。GitHub Actions（`.github/workflows/ci.yml`）会在 PR 上跑同样的两条检查。CI 没有通过的 PR 不合并。

一个 PR 叠在另一个 PR 上时，先合下面那个，再把上面那个的目标分支改成 `main`，CI 会重新跑一遍。

## 3. 合并后全量测试

PR 合进 `main` 之后，CI 会在 `main` 上再跑一遍全部测试。这一遍没有通过，就先修好 `main`，再合下一个 PR。

## 测不到的部分

这些测试都跑在电脑上，喇叭、麦克风、按键、GPS 和摄像头都是程序假扮的。它们说明代码逻辑没有被改坏，不能说明真手杖上的硬件、音量、识别率和算力没问题。涉及硬件的改动，合并前仍要在 Pi 上实测。
