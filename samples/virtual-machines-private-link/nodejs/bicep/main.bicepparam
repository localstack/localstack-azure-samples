using 'main.bicep'

// deploy.sh exports these; the defaults are what an emulator run uses. FRONTEND_TYPE picks the variant
// (ApplicationGateway or LoadBalancer), and SSH_PUBLIC_KEY is the public half of the key pair deploy.sh generates.
param prefix = readEnvironmentVariable('PREFIX', 'local')
param suffix = readEnvironmentVariable('SUFFIX', 'test')
param frontendType = readEnvironmentVariable('FRONTEND_TYPE', 'ApplicationGateway')
param vmSize = readEnvironmentVariable('VM_SIZE', 'Standard_B1s')
param sshPublicKey = readEnvironmentVariable('SSH_PUBLIC_KEY')
