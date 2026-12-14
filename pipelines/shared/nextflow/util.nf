
def memoryBudget(mem, frac = 0.8, min_headroom_mb = 1024, min_budget_mb = 256) {
    // Compute a memory limit to hand to a tool (DuckDB, CD-HIT, ...) that sits below the
    // task's allocation. A tool's own limit rarely covers everything the process uses
    // (interpreter, allocator, per-thread state), so without headroom the scheduler can
    // OOM-kill the job. Returns the smaller of frac * mem and mem - min_headroom_mb, but
    // never less than min_budget_mb. Callers format the result for their tool, e.g.
    //   DuckDB: "${memoryBudget(task.memory).toMega()}MiB"
    //   CD-HIT: -M ${memoryBudget(task.memory, 0.9).toMega()}
    if (mem == null) {
        log.warn "memoryBudget: task.memory is null; falling back to default 5.GB allocation"
        mem = new nextflow.util.MemoryUnit(5L * 1024L * 1024L * 1024L)
    } else if (!(mem instanceof nextflow.util.MemoryUnit)) {
        throw new IllegalArgumentException(
            "memoryBudget: expected a MemoryUnit (e.g. task.memory) but got " +
            "${mem.getClass().name}; set a memory allocation for this process"
        )
    }
    def total_mb = mem.toMega()
    def budget_mb = Math.min((long)(total_mb * frac), total_mb - min_headroom_mb)
    return new nextflow.util.MemoryUnit(Math.max(budget_mb, (long)min_budget_mb) * 1024L * 1024L)
}


def getCleanFilename(job_name, default_name) {
    // Create a clean job name for the file
    def clean_file_name = job_name
        .replaceAll(/[^\p{ASCII}]/, "")
        .replaceAll(/[^a-zA-Z0-9_\-\.]/, "_")
        .replaceAll(/^[_-]+|[_-]+$/, "");
    def file_name = (clean_file_name ?: default_name) + ".xgmml"
    return file_name
}


def prepareSsnFilename(default_name) {
    def final_job_name = prepareJobName(default_name)
    def file_name = getCleanFilename(final_job_name, default_name)
    return file_name
}


def prepareJobName(default_name) {
    def job_name = params.job_name ? params.job_name + " " + default_name : default_name
    def final_job_name = params.job_id ? params.job_id + "_" + job_name : job_name
    return final_job_name
}


process unzip_ssn {
    input:
        path ssn_zipped

    output:
        path "ssn____local.xgmml"

    script:
    """
    perl $projectDir/../shared/perl/unzip_xgmml_file.pl --in $ssn_zipped --out ssn____local.xgmml
    """
}


process zip_files {
    publishDir params.final_output_dir, mode: "copy"

    input:
        path file_to_zip

    output:
        path "${file_to_zip}.zip"

    script:
    """
    zip "${file_to_zip}.zip" "${file_to_zip}"
    """
}


process merge_stats {
    publishDir params.final_output_dir, mode: "copy"

    input:
        path stats_files, stageAs: 'inputs/*'

    output:
        path "stats.json"

    script:
    """
    python $projectDir/../shared/python/merge_stats.py --input inputs/* --output stats.json
    """
}


def gitOutput(args, trim = true) {
    // Run a git command against the repo checkout that holds the running pipeline and return
    // its stdout (trimmed unless trim is false), or null if git is missing or the command fails
    // (e.g. the code was installed from a tarball without a .git directory). Failures are
    // logged as warnings with git's stderr so the cause shows up in nextflow.log.
    try {
        def proc = (["git", "-C", projectDir.toString()] + args).execute()
        def out = new StringBuffer()
        def err = new StringBuffer()
        proc.waitForProcessOutput(out, err)
        if (proc.exitValue() != 0) {
            log.warn "git ${args.join(' ')} failed in ${projectDir} (exit ${proc.exitValue()}): ${err.toString().trim()}"
            return null
        }
        return trim ? out.toString().trim() : out.toString()
    } catch (IOException e) {
        log.warn "Could not run git in ${projectDir}: ${e.message}"
        return null
    }
}


def gitStatusFiles() {
    // Map each modified, staged, deleted, or untracked path in the repo checkout to its
    // two-letter `git status --porcelain` code (e.g. " M", "A ", "??"), sorted by path.
    // Untracked directories are listed once as "dir/", and ignored files are not listed.
    // Renames and copies are keyed as "old -> new". Returns an empty map for a clean checkout
    // and null when git is unavailable.
    // -z keeps paths unquoted and stops trimming from eating a leading space in the code.
    def status = gitOutput(["status", "--porcelain=v1", "-z"], false)
    if (status == null) {
        return null
    }
    def files = new TreeMap()
    def entries = status.split("\u0000") as List
    def i = 0
    while (i < entries.size()) {
        def entry = entries[i++]
        if (entry.length() < 4) {
            continue
        }
        def code = entry.substring(0, 2)
        def path = entry.substring(3)
        // For renames and copies the entry after the new path holds the original path
        if ((code.contains("R") || code.contains("C")) && i < entries.size()) {
            path = "${entries[i++]} -> ${path}".toString()
        }
        files[path] = code
    }
    return files
}


def runInfoFile() {
    // Location of the JSON file that records which code and Nextflow version produced a run,
    // or null when no output directory was given
    return params.final_output_dir ? file("${params.final_output_dir}/run_info.json") : null
}


def collectRunInfo() {
    // Gather the repo commit, the workflow script name (e.g. "est.nf"), Nextflow runtime
    // details, and params (sorted by name) for the current run. workflow.commitId is only set
    // when Nextflow pulls the pipeline from a repository, so ask git directly. repo_dirty lists
    // local changes and untracked files, which are expected in deployed checkouts with
    // machine-specific config.
    return [
        repo_commit: gitOutput(["rev-parse", "HEAD"]) ?: "unknown",
        repo_dirty: gitStatusFiles(),
        script_name: workflow.scriptName,
        start_time: workflow.start.toString(),
        params: jsonSafe(new TreeMap(params)),
        nextflow_version: nextflow.version.toString(),
        nextflow_build: nextflow.build.toString(),
    ]
}


def jsonSafe(value) {
    // Convert a value into types JsonOutput writes cleanly. Params can hold Nextflow types such
    // as MemoryUnit (20.GB), Duration, or Path, which would otherwise be serialized as objects
    // full of getters, so anything that is not a JSON primitive is written as its string form.
    if (value == null || value instanceof Boolean || value instanceof Number) {
        return value
    }
    if (value instanceof Map) {
        return value.collectEntries { k, v -> [(k.toString()): jsonSafe(v)] }
    }
    if (value instanceof Collection) {
        return value.collect { jsonSafe(it) }
    }
    return value.toString()
}


def writeJsonFile(target, data) {
    // Write data as pretty-printed JSON, going through a temporary file in the same directory
    // so that a run killed mid-write never leaves a truncated file behind
    target.parent.mkdirs()
    def tmp = file("${target}.tmp")
    tmp.text = groovy.json.JsonOutput.prettyPrint(groovy.json.JsonOutput.toJson(data)) + "\n"
    java.nio.file.Files.move(tmp, target, java.nio.file.StandardCopyOption.REPLACE_EXISTING)
}


def writeRunInfo() {
    // Record the EST commit and Nextflow version at the start of a run. Call this as the first
    // statement of an entry workflow so the file exists even if the run is later killed.
    // A resumed run into the same output directory overwrites the previous record.
    def target = runInfoFile()
    if (target == null) {
        error "params.final_output_dir must be set to record run info"
    }
    writeJsonFile(target, collectRunInfo())
}


def cpuHours() {
    // Total CPU hours for the run, the same quantity as the "CPU hours" line Nextflow prints at
    // the end of a run: realtime x cpus summed over succeeded, failed (including retried and
    // ignored), and cached tasks. Rounded to three decimals rather than Nextflow's one, and
    // never replaced by "(a few seconds)". Returns null if the stats are unavailable.
    try {
        def stats = workflow.stats
        def millis = [stats.succeedDuration, stats.failedDuration, stats.cachedDuration].sum { it.toMillis() }
        return (millis / 3_600_000).setScale(3, java.math.RoundingMode.HALF_UP)
    } catch (Exception e) {
        log.warn "Could not compute CPU hours: ${e.message}"
        return null
    }
}


def taskCounts() {
    // Number of tasks in each end state for the run, from workflow.stats. On a resumed run,
    // cached counts tasks reused from the earlier run; retries and ignored show how often an
    // errorStrategy recovered from a failure. Returns null if the stats are unavailable.
    try {
        def stats = workflow.stats
        return [
            succeeded: stats.succeededCount,
            failed: stats.failedCount,
            ignored: stats.ignoredCount,
            cached: stats.cachedCount,
            retries: stats.retriesCount,
            aborted: stats.abortedCount,
        ]
    } catch (Exception e) {
        log.warn "Could not collect task counts: ${e.message}"
        return null
    }
}


def efiExitCodeName(code) {
    def names = [
        0: 'EX_OK', 1: 'EX_GENERAL', 2: 'EX_CLI_USAGE',
        64: 'EX_USAGE', 65: 'EX_DATAERR', 66: 'EX_NOINPUT',
        69: 'EX_UNAVAILABLE', 70: 'EX_SOFTWARE', 71: 'EX_OSERR',
        73: 'EX_CANTCREAT', 74: 'EX_IOERR', 75: 'EX_TEMPFAIL',
        76: 'EX_PROTOCOL', 77: 'EX_NOPERM', 78: 'EX_CONFIG',
        80: 'EX_EFI_FASTA_SINGLE_SEQ', 81: 'EX_EFI_NUCLEOTIDE_SEQ',
        82: 'EX_EFI_TAXONOMY_EMPTY', 83: 'EX_EFI_NO_GENOMIC_CONTEXT',
        84: 'EX_EFI_BLAST_NO_HITS', 85: 'EX_EFI_MAX_EDGES_EXCEEDED',
        86: 'EX_EFI_EMPTY_SOURCE', 87: 'EX_EFI_INVALID_SSN',
        88: 'EX_EFI_INVALID_QUERY_FORMAT', 89: 'EX_EFI_INVALID_FILTER_SPEC',
    ]
    if (code == null) {
        return null
    }
    return names.get(code as Integer, 'EX_GENERAL')
}


def parseEfiError(errorMessage, errorReport, exitStatus) {
    def pattern = ~/\[EFI_ERROR\s+code=(\d+)\s+name=([A-Z0-9_]+)\]\s*([^\r\n]*)/
    def parsedCode = exitStatus
    def parsedName = efiExitCodeName(exitStatus)
    def userMessage = null

    for (def blob : [errorMessage, errorReport]) {
        if (!blob) {
            continue
        }
        def matcher = (blob.toString() =~ pattern)
        if (matcher.find()) {
            parsedCode = matcher.group(1).toInteger()
            parsedName = matcher.group(2)
            userMessage = matcher.group(3)?.trim()
            break
        }
    }

    if (!userMessage && errorMessage) {
        userMessage = errorMessage.toString().trim()
    }

    return [
        task_exit_status: parsedCode,
        error_code_name: parsedName,
        user_message: userMessage,
    ]
}


def writeRunCompletion() {
    // Add the run's final status to the run info file from workflow.onComplete. exitStatus is
    // the failing task's exit code (not the nextflow launcher's), 0 on success, and null for
    // failures outside a task or when the task's exit code was never written. errorMessage is
    // the failing task's stderr (or stdout), and errorReport is Nextflow's full error report;
    // both are null on success. A file without a "success" key belongs to a run that never
    // reached this handler (e.g. a killed head job). If the start record is missing or
    // unreadable, it is rebuilt so the file still names the code that ran. Failures are logged
    // rather than thrown so they do not hide the workflow's own error.
    try {
        def target = runInfoFile()
        if (target == null) {
            log.warn "params.final_output_dir is not set; skipping run completion info"
            return
        }
        def info = null
        if (target.exists()) {
            try {
                info = new groovy.json.JsonSlurper().parseText(target.text)
            } catch (Exception e) {
                log.warn "Could not parse ${target}; rebuilding it: ${e.message}"
            }
        }
        if (!(info instanceof Map)) {
            info = collectRunInfo()
        }
        def parsedError = workflow.success
            ? [task_exit_status: 0, error_code_name: 'EX_OK', user_message: null]
            : parseEfiError(workflow.errorMessage, workflow.errorReport, workflow.exitStatus)

        info.putAll([
            success: workflow.success,
            complete_time: workflow.complete?.toString(),
            duration: workflow.duration?.toString(),
            cpu_hours: cpuHours(),
            task_counts: taskCounts(),
            exitStatus: workflow.exitStatus,
            task_exit_status: parsedError.task_exit_status,
            error_code_name: parsedError.error_code_name,
            user_message: parsedError.user_message,
            errorMessage: workflow.errorMessage,
            errorReport: workflow.errorReport,
        ])
        writeJsonFile(target, info)

        if (!workflow.success) {
            def summaryTarget = file("${params.final_output_dir}/error_summary.json")
            writeJsonFile(summaryTarget, [
                success: false,
                script_name: workflow.scriptName,
                complete_time: workflow.complete?.toString(),
                task_exit_status: parsedError.task_exit_status,
                error_code_name: parsedError.error_code_name,
                user_message: parsedError.user_message,
                error_message: workflow.errorMessage,
            ])
        }
    } catch (Exception e) {
        log.warn "Could not write run completion info: ${e.message}"
    }
}

