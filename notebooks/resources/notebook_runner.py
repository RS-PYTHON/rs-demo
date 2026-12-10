# Copyright 2023-2026 Airbus, CS Group
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

"""
Run a notebook with papermill in a subprocess, from another notebook.

Unlike the papermill command line:
- The kernel uses the IPC transport instead of the TCP one, as in
  local-mode/scripts/run-notebooks-from-container.sh: the kernel runs on the
  same machine anyway, and over TCP without CurveZMQ keys, ipykernel >= 7
  logs "Kernel is running over TCP without encryption". The papermill
  command line cannot change the kernel transport.
- The PREFECT_DEBUG_MODE env var is removed from the env of the subprocess:
  init_demo copies the env vars of the 'env-vars' Prefect block into
  os.environ, and this block enables the debug mode for the flow runs. The
  kernel of the notebook would inherit it, and print all the DEBUG logs of
  Prefect.
- Only the outputs of the notebook are printed, without the papermill
  messages around them ("Executing Cell 1"...).
- The notebook runs in its own directory, as in Jupyter, so it can read the
  files next to it with relative paths. The papermill command line runs it
  in the current directory.
"""

import json
import logging
import os

# The subprocess runs this module with the current Python interpreter
import subprocess  # nosec B404
import sys
import tempfile
from pathlib import Path

# Env vars of the current kernel that are not passed to the notebook
ENV_VARS_TO_REMOVE = ["PREFECT_DEBUG_MODE"]

# Messages of papermill that are not printed, only the notebook outputs are
PAPERMILL_MESSAGES = (
    "Input Notebook:",
    "Output Notebook:",
    "Working directory:",
    "Executing notebook with kernel:",
    "Executing Cell ",
    "Ending Cell ",
)


def papermill_command(
    input_path: str | Path,
    output_path: str | Path,
    parameters: dict | None = None,
) -> list[str]:
    """
    Return the command line that runs a notebook with papermill and prints
    its outputs, to run with the env returned by papermill_env.

    Args:
        input_path: Notebook to run.
        output_path: Executed notebook, with its outputs.
        parameters: Parameters of the notebook, see
            https://papermill.readthedocs.io/en/latest/usage-parameterize.html
    """
    return [
        sys.executable,
        "-u",
        "-m",
        __name__,
        str(input_path),
        str(output_path),
        json.dumps(parameters or {}),
    ]


def papermill_env() -> dict[str, str]:
    """
    Return the env of the papermill subprocess: the env of the current
    kernel, without the ENV_VARS_TO_REMOVE.
    """
    env = dict(os.environ)
    for key in ENV_VARS_TO_REMOVE:
        env.pop(key, None)
    return env


def run_notebook(
    input_path: str | Path,
    output_path: str | Path,
    parameters: dict | None = None,
) -> None:
    """
    Run a notebook with papermill in a subprocess, print its outputs, and
    raise an error if it fails.

    Args:
        input_path: Notebook to run.
        output_path: Executed notebook, with its outputs.
        parameters: Parameters of the notebook, see
            https://papermill.readthedocs.io/en/latest/usage-parameterize.html
    """
    # The command runs this module with the current Python interpreter
    with subprocess.Popen(  # nosec B603
        papermill_command(input_path, output_path, parameters),
        env=papermill_env(),
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
    ) as proc:
        for line in proc.stdout or []:
            if line := line.rstrip():
                print(line)
    if proc.returncode:
        raise RuntimeError(
            f"The execution of {input_path} failed: "
            f"see its executed notebook {output_path}",
        )


def _skip_papermill_messages(record: logging.LogRecord) -> bool:
    """Logging filter that skips the PAPERMILL_MESSAGES."""
    return not record.getMessage().startswith(PAPERMILL_MESSAGES)


def _main() -> None:
    """Run the notebook given on the command line by papermill_command."""
    # Only needed in the subprocess
    # pylint: disable=import-outside-toplevel,import-error
    import papermill
    from papermill.exceptions import PapermillExecutionError
    from traitlets.config import Config

    input_path, output_path = sys.argv[1], sys.argv[2]
    parameters = json.loads(sys.argv[3])

    # papermill logs the outputs of the notebook
    logging.basicConfig(level=logging.INFO, format="%(message)s")
    logging.getLogger("papermill").addFilter(_skip_papermill_messages)

    # The IPC socket files go to a temporary directory: by default they are
    # created in the notebook directory
    with tempfile.TemporaryDirectory() as ipc_dir:
        config = Config(
            KernelManager={
                "transport": "ipc",
                "ip": os.path.join(ipc_dir, "kernel"),
            },
        )
        try:
            papermill.execute_notebook(
                input_path,
                output_path,
                parameters=parameters,
                log_output=True,
                progress_bar=False,
                cwd=os.path.dirname(os.path.abspath(input_path)),
                config=config,
            )
        except PapermillExecutionError as error:
            # Print the error of the notebook, not the papermill traceback
            print(
                f"Error in cell [{error.exec_count}] of {input_path}:",
                file=sys.stderr,
            )
            print("\n".join(error.traceback), file=sys.stderr)
            sys.exit(1)


if __name__ == "__main__":
    _main()
