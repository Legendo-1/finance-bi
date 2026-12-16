# Design decisions

Short notes on what was built and why, phase by phase.

## Project setup

- **`src/` layout + `pip install -e .`**: the package is importable the same way from the CLI (`python -m pipeline`), tests and scheduled jobs, without path hacks.
- **Minimal dependencies** (`pyodbc`, `requests`, `python-dotenv`, `pytest`): transformations run as T-SQL inside SQL Server, so pandas/ORMs are not needed. Fewer dependencies = easier to install and explain.
- **Configuration in `.env`** (gitignored) with a committed `.env.example`: secrets and machine-specific settings stay out of version control.
- **Windows authentication** to local SQL Server Express: no passwords stored anywhere. `TrustServerCertificate=yes` because the local dev instance uses a self-signed certificate (ODBC Driver 18 encrypts by default).
