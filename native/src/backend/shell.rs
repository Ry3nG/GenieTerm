// Copyright 2026, GenieTerm. Apache-2.0.

use anyhow::{Context, Result};
use std::{collections::BTreeMap, env, fs, os::unix::fs::symlink, path::Path};

pub(super) struct Shell {
    pub path: String,
    pub args: Vec<String>,
    pub env: BTreeMap<String, String>,
}

macro_rules! integration {
    ($name:literal) => {
        include_str!(concat!(
            "../../../pkg/util/shellutil/shellintegration/",
            $name
        ))
    };
}

impl Shell {
    pub fn current() -> Self {
        let mut vars: BTreeMap<_, _> = env::vars_os()
            .filter_map(|(k, v)| Some((k.into_string().ok()?, v.into_string().ok()?)))
            .collect();
        for name in [
            "WAVETERM_JWT",
            "WAVETERM_SWAPTOKEN",
            "WAVETERM_PUBLICKEY",
            "WAVETERM_BLOCKID",
        ] {
            vars.remove(name);
        }
        vars.insert("TERM".into(), "xterm-256color".into());
        vars.insert("COLORTERM".into(), "truecolor".into());
        vars.insert("TERM_PROGRAM".into(), "GenieTerm".into());
        let path = vars
            .get("SHELL")
            .filter(|p| Path::new(p).is_absolute())
            .cloned()
            .unwrap_or_else(|| "/bin/zsh".into());
        Self {
            path,
            args: vec!["-i".into()],
            env: vars,
        }
    }

    pub fn integrate(&mut self, dir: &Path, helper: &Path) -> Result<()> {
        let bin = dir.join("bin");
        fs::create_dir(&bin)?;
        symlink(helper, bin.join("genie"))?;
        symlink(helper, bin.join("wsh"))?;
        let bindir = bin
            .to_str()
            .context("shell integration requires a UTF-8 path")?;
        let quoted = format!("'{}'", bindir.replace('\'', "'\\''"));
        let expand = |template: &str| {
            template
                .replace("{{.WSHBINDIR}}", &quoted)
                .replace("{{.HELPERCMD}}", "genie")
        };
        let rcdir = dir.join("shell");
        fs::create_dir(&rcdir)?;
        match Path::new(&self.path).file_name().and_then(|s| s.to_str()) {
            Some("zsh") => {
                let original = self
                    .env
                    .insert("ZDOTDIR".into(), rcdir.to_string_lossy().into_owned());
                if let Some(original) = original {
                    self.env
                        .insert("GENIETERM_ORIGINAL_ZDOTDIR".into(), original);
                } else {
                    self.env.remove("GENIETERM_ORIGINAL_ZDOTDIR");
                }
                let files = [
                    (".zshenv", integration!("zsh_zshenv.sh")),
                    (".zprofile", integration!("zsh_zprofile.sh")),
                    (".zshrc", integration!("zsh_zshrc.sh")),
                    (".zlogin", integration!("zsh_zlogin.sh")),
                ];
                for (name, template) in files {
                    let mut contents = expand(template)
                        .replace("~/.z", "\"${GENIETERM_ORIGINAL_ZDOTDIR:-$HOME}\"/.z");
                    if name == ".zlogin" {
                        contents.push_str("\nif [[ -z ${ZDOTDIR+x} && -n ${GENIETERM_ORIGINAL_ZDOTDIR+x} ]]; then export ZDOTDIR=\"$GENIETERM_ORIGINAL_ZDOTDIR\"; fi\nunset GENIETERM_ORIGINAL_ZDOTDIR\n");
                    }
                    fs::write(rcdir.join(name), contents)?;
                }
                self.args = vec!["-il".into()];
            }
            Some("bash") => {
                let rc = rcdir.join(".bashrc");
                fs::write(&rc, expand(integration!("bash_bashrc.sh")))?;
                fs::write(
                    rcdir.join("bash_preexec.sh"),
                    integration!("bash_preexec.sh"),
                )?;
                self.args = vec![
                    "--rcfile".into(),
                    rc.to_string_lossy().into_owned(),
                    "-i".into(),
                ];
            }
            _ => {}
        }
        Ok(())
    }
}
