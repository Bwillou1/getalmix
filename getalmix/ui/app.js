const form = document.querySelector('#assemble-form');
const submit = document.querySelector('#submit');
const jobPanel = document.querySelector('#job');
const statusLabel = document.querySelector('#status');
const jobId = document.querySelector('#job-id');
const result = document.querySelector('#result');
let activeJob = null;
let pollTimer = null;

function showJob(job) {
  jobPanel.hidden = false;
  jobId.textContent = job.id ? job.id.slice(0, 12) : '';
  statusLabel.classList.toggle('error', job.status === 'error');
  jobPanel.classList.toggle('done', job.status === 'done');
  jobPanel.classList.toggle('error', job.status === 'error');
  if (job.status === 'done') {
    statusLabel.textContent = 'Assembly complete';
    result.hidden = false;
    result.textContent = JSON.stringify(job.result, null, 2);
    submit.disabled = false;
  } else if (job.status === 'error') {
    statusLabel.textContent = 'Failed';
    result.hidden = false;
    result.textContent = job.error || 'Unknown error';
    submit.disabled = false;
  } else {
    statusLabel.textContent = job.status === 'running' ? 'Assembly in progress...' : 'Queued';
    result.hidden = true;
    submit.disabled = true;
  }
}

async function poll() {
  if (!activeJob) return;
  try {
    const response = await fetch('/api/jobs/' + encodeURIComponent(activeJob));
    const job = await response.json();
    if (!response.ok) throw new Error(job.error || 'Unable to read job');
    showJob(job);
    if (job.status === 'pending' || job.status === 'running') {
      pollTimer = setTimeout(poll, 900);
    } else {
      activeJob = null;
      if (pollTimer) clearTimeout(pollTimer);
    }
  } catch (error) {
    statusLabel.textContent = 'Connection error';
    statusLabel.classList.add('error');
    result.hidden = false;
    result.textContent = error.message;
    submit.disabled = false;
    activeJob = null;
  }
}

form.addEventListener('submit', async (event) => {
  event.preventDefault();
  if (activeJob) return;
  result.hidden = true;
  statusLabel.classList.remove('error');
  const payload = {
    url: document.querySelector('#url').value,
    output_dir: document.querySelector('#output-dir').value || './getalmix-output',
    output_name: document.querySelector('#output-name').value || null,
    language: document.querySelector('#language').value || null,
    skill: document.querySelector('#skill').value || null,
    overwrite: document.querySelector('#overwrite').checked
  };
  submit.disabled = true;
  jobPanel.hidden = false;
  statusLabel.textContent = 'Sending request...';
  try {
    const response = await fetch('/api/assemble', {
      method: 'POST',
      headers: {'Content-Type': 'application/json'},
      body: JSON.stringify(payload)
    });
    const job = await response.json();
    if (!response.ok) throw new Error(job.error || 'Request rejected');
    activeJob = job.id;
    showJob(job);
    poll();
  } catch (error) {
    statusLabel.textContent = 'Request denied';
    statusLabel.classList.add('error');
    result.hidden = false;
    result.textContent = error.message;
    submit.disabled = false;
  }
});

fetch('/api/skills').then(response => response.json()).then(data => {
  const select = document.querySelector('#skill');
  (data.skills || []).forEach(skill => {
    const option = document.createElement('option');
    option.value = skill.name;
    option.textContent = skill.name + (skill.native ? ' | native' : ' | external');
    select.appendChild(option);
  });
}).catch(() => { /* automatic detection still works without this list */ });
