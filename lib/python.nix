# Packages stdlib-style Python programs (mkPyScript), and runs their unit tests
# (mkPyTests) and type checks (mkPyTypes).
#
# A function: `lh.lib.python { inherit pkgs; }` in a NixOS module,
# `inputs.lh-nixlib.lib.python { inherit pkgs; }` in a flake.
{
  pkgs,
  lib ? pkgs.lib,
}:
let
  isPy = f: f.hasExt "py";
  isTest = f: lib.hasPrefix "test_" f.name;

  # Unit tests, discovered (`test_*.py`) in each of `dirs` separately: tools
  # import siblings by bare name, so one discover from `root` would mix their
  # module namespaces. The source is a fileset of the `.py` files under `dirs`
  # plus `extraFiles`, so the check rebuilds only when one of those changes —
  # never `${./.}` or `cd ${../..}`.
  mkPyTests =
    {
      name,
      # Path the fileset is rooted at; the tests run from there, and `dirs` are
      # relative to it.
      root,
      dirs ? [ "." ],
      # More files or filesets the tests read (fixtures, templates).
      extraFiles ? [ ],
      python ? pkgs.python3,
      nativeBuildInputs ? [ ],
      # Discover with `-t .`: the test directories are packages whose modules
      # use relative imports.
      topLevel ? false,
    }:
    let
      src = lib.fileset.toSource {
        inherit root;
        fileset = lib.fileset.unions (
          extraFiles ++ map (dir: lib.fileset.fileFilter isPy (root + "/${dir}")) dirs
        );
      };
    in
    pkgs.runCommand "${name}-tests" { inherit nativeBuildInputs; } ''
      cd ${src}
      export PYTHONDONTWRITEBYTECODE=1
      ${lib.concatMapStrings (dir: ''
        echo "== ${name}: ${dir}"
        ${python.interpreter} -m unittest discover -s ${dir} -p 'test_*.py'${lib.optionalString topLevel " -t ."}
      '') dirs}
      touch $out
    '';

  # pyright over `dirs` (tests included). Each directory is its own execution
  # environment whose import roots are `extraPaths` plus the directory itself,
  # because the tools import their siblings by bare name. The source is a
  # fileset of the `.py` files under `dirs` and `extraFiles`, as in mkPyTests.
  mkPyTypes =
    {
      name,
      root,
      dirs,
      # Import roots every directory also resolves against.
      extraPaths ? [ ],
      extraFiles ? [ ],
      python ? pkgs.python3,
      mode ? "standard",
    }:
    let
      src = lib.fileset.toSource {
        inherit root;
        fileset = lib.fileset.unions (
          extraFiles ++ map (dir: lib.fileset.fileFilter isPy (root + "/${dir}")) dirs
        );
      };
      config = pkgs.writeText "pyrightconfig.json" (
        builtins.toJSON {
          include = dirs;
          inherit (python) pythonVersion;
          typeCheckingMode = mode;
          executionEnvironments = map (dir: {
            root = dir;
            extraPaths = extraPaths ++ [ dir ];
          }) dirs;
        }
      );
    in
    pkgs.runCommand "${name}-pyright" { nativeBuildInputs = [ pkgs.pyright ]; } ''
      export HOME=$TMPDIR
      cp -r ${src} work
      chmod -R u+w work
      cd work
      # Relative paths in a pyright config resolve against its own directory.
      cp ${config} pyrightconfig.json
      pyright --pythonpath ${python.interpreter}
      touch $out
    '';

  # A Python program: its `.py` files (tests left out) in
  # `$out/libexec/<name>/`, the entry renamed to `<name>` with a shebang for
  # `python`, so the process is called `<name>` and its siblings import by bare
  # name. `$out/bin/<name>` is a symlink to it, or a wrapper when there is a
  # PATH or environment to set.
  #
  # Configuration goes in through `env` (or a JSON file whose path is in
  # `env`), never by substituting into the source. The wrapper exports it
  # unconditionally, so the caller's environment cannot override it.
  mkPyScript =
    {
      name,
      # A `.py` file, or a directory holding the program and its modules.
      src,
      # For a directory `src`: the entry file, at the top of the directory.
      main ? null,
      # For a directory `src`: what to install, relative to it (default: all of it).
      # Only `.py` files that are not `test_*.py` are ever installed.
      include ? null,
      python ? pkgs.python3,
      runtimeInputs ? [ ],
      env ? { },
      # A test derivation (mkPyTests). The program builds only if it passes;
      # also `passthru.tests`, for a flake check.
      tests ? null,
      meta ? { },
    }:
    let
      isDir = main != null;
      entry = if isDir then main else baseNameOf src;
      files = lib.fileset.toSource {
        root = src;
        fileset = lib.fileset.intersection (lib.fileset.fileFilter (f: isPy f && !isTest f) src) (
          if include == null then src else lib.fileset.unions (map (p: src + "/${p}") include)
        );
      };
      wrapped = runtimeInputs != [ ] || env != { };
      str = v: if builtins.isPath v || lib.isDerivation v then "${v}" else toString v;
      # Not makeWrapper: its --prefix splits a PATH value and prepends each
      # entry on its own, which reverses runtimeInputs' order.
      wrapper = lib.concatLines (
        [ "#!${pkgs.runtimeShell}" ]
        ++ lib.optional (
          runtimeInputs != [ ]
        ) "export PATH=${lib.escapeShellArg (lib.makeBinPath runtimeInputs)}\${PATH:+:$PATH}"
        ++ lib.mapAttrsToList (k: v: "export ${k}=${lib.escapeShellArg (str v)}") env
        ++ [ ''exec ${placeholder "out"}/libexec/${name}/${name} "$@"'' ]
      );
    in
    assert lib.assertMsg (
      !isDir || !lib.hasInfix "/" main
    ) "mkPyScript ${name}: main must sit at the top of src";
    assert lib.assertMsg (
      !isDir || !(builtins.pathExists (src + "/${name}"))
    ) "mkPyScript ${name}: src already has an entry called ${name}";
    pkgs.runCommand name
      (
        lib.optionalAttrs wrapped {
          inherit wrapper;
          passAsFile = [ "wrapper" ];
        }
        // {
          passthru = lib.optionalAttrs (tests != null) { inherit tests; };
          meta = {
            mainProgram = name;
          }
          // meta;
        }
      )
      ''
        ${lib.optionalString (tests != null) ": tests passed: ${tests}"}
        lib=$out/libexec/${name}
        mkdir -p $lib $out/bin
        ${
          if isDir then
            ''
              cp -r ${files}/. $lib/
              chmod -R u+w $lib
              rm $lib/${entry}
            ''
          else
            ""
        }
        # The entry: an existing shebang line is replaced, not kept as a second one.
        source=${if isDir then "${files}/${entry}" else src}
        {
          echo "#!${python.interpreter}"
          if head -n1 "$source" | grep -q '^#!'; then tail -n +2 "$source"; else cat "$source"; fi
        } > $lib/${name}
        chmod +x $lib/${name}
        ${
          if wrapped then
            "install -m 755 $wrapperPath $out/bin/${name}"
          else
            "ln -s $lib/${name} $out/bin/${name}"
        }
      '';
in
{
  inherit mkPyScript mkPyTests mkPyTypes;
}
